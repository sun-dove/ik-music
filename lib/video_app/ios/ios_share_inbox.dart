import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/share/deep_link_service.dart';
import '../../core/share/share_links.dart';

const iosShareInboxRoute = '/ios-share-inbox';
const _channel = MethodChannel('app.videomusic.player/files');
final iosShareSearchProvider = Provider<Future<void> Function(String)?>(
  (ref) => null,
);

class _Entry {
  const _Entry(this.id, this.preview, this.error);
  final String id, preview;
  final String? error;
}

Future<List<_Entry>> _list() async {
  final entries = await _channel.invokeListMethod<Object?>('listShares') ?? [];
  return [
    for (final raw in entries)
      if (raw is Map && raw['id'] is String)
        _Entry(
          raw['id'] as String,
          raw['preview'] as String? ?? '',
          raw['error'] as String?,
        ),
  ];
}

class IosShareInboxRuntime extends StatefulWidget {
  const IosShareInboxRuntime({
    super.key,
    required this.onOpen,
    required this.onKnownText,
    required this.child,
  });
  final VoidCallback onOpen;
  final Future<void> Function(String) onKnownText;
  final Widget child;
  @override
  State<IosShareInboxRuntime> createState() => _IosShareInboxRuntimeState();
}

class _IosShareInboxRuntimeState extends State<IosShareInboxRuntime>
    with WidgetsBindingObserver {
  Set<String> _announced = {};
  int _request = 0;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_check());
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_check());
  }

  Future<void> _check() async {
    final request = ++_request;
    try {
      final entries = await _list();
      if (!mounted || request != _request) return;
      final ids = entries.map((item) => item.id).toSet();
      if (ids.difference(_announced).isNotEmpty) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text('系统分享收件箱有 ${ids.length} 条内容'),
            action: SnackBarAction(label: '查看', onPressed: widget.onOpen),
          ),
        );
      }
      _announced = ids;
    } on MissingPluginException {
      // 兼容尚未注册此通道的旧宿主。
    } on PlatformException {
      // 文件保护在设备锁定时可能拒绝访问，回到前台或手动打开收件箱可重试。
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _ShareActions(
    open: widget.onOpen,
    useKnown: widget.onKnownText,
    child: widget.child,
  );
}

class _ShareActions extends InheritedWidget {
  const _ShareActions({
    required this.open,
    required this.useKnown,
    required super.child,
  });
  final VoidCallback open;
  final Future<void> Function(String) useKnown;
  @override
  bool updateShouldNotify(_ShareActions oldWidget) =>
      open != oldWidget.open || useKnown != oldWidget.useKnown;
}

class IosShareInboxButton extends StatelessWidget {
  const IosShareInboxButton({super.key});
  @override
  Widget build(BuildContext context) {
    final actions = context.dependOnInheritedWidgetOfExactType<_ShareActions>();
    if (actions == null) return const SizedBox.shrink();
    return IconButton(
      icon: const Icon(Icons.inbox_outlined),
      tooltip: '系统分享',
      onPressed: actions.open,
    );
  }
}

class IosShareInboxPage extends ConsumerStatefulWidget {
  const IosShareInboxPage({super.key});
  @override
  ConsumerState<IosShareInboxPage> createState() => _IosShareInboxPageState();
}

class _IosShareInboxPageState extends ConsumerState<IosShareInboxPage> {
  final List<_Entry> _entries = [];
  bool _busy = true;
  String? _error;
  @override
  void initState() {
    super.initState();
    unawaited(_run(() async {}));
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      final entries = await _list();
      if (mounted) {
        setState(() {
          _entries
            ..clear()
            ..addAll(entries);
        });
      }
    } on PlatformException catch (error) {
      if (mounted) setState(() => _error = error.message ?? '无法读取分享文稿');
    } catch (error) {
      if (mounted) setState(() => _error = '无法处理这条分享：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _review(_Entry entry) async {
    final text = await _channel.invokeMethod<String>('readShare', entry.id);
    if (!mounted || text == null) return;
    final actions = context.getInheritedWidgetOfExactType<_ShareActions>();
    final target = ShareLinks.classify(text);
    final document = InboundLinkHandler.transferPayloadOf(text) != null;
    final known = document || target != null;
    final search = ref.read(iosShareSearchProvider);
    final preview = text.characters.take(2000).toString();
    setState(() => _busy = false);
    final use = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('收到的分享'),
        content: SingleChildScrollView(
          child: SelectableText(
            preview.length == text.length
                ? text
                : '$preview\n\n（显示前 2000 个字符，处理时使用全文）',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('返回'),
          ),
          FilledButton(
            onPressed: (known ? actions != null : search != null)
                ? () => Navigator.pop(dialog, true)
                : null,
            child: Text(
              !document && target is SongLinkTarget
                  ? '播放歌曲'
                  : known
                  ? '导入歌单'
                  : '在音乐平台搜索',
            ),
          ),
        ],
      ),
    );
    if (use != true || !mounted) return;
    if (known) {
      await actions!.useKnown(text);
    } else {
      await search!(text);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('系统分享'),
      actions: [
        IconButton(
          tooltip: '重新读取',
          icon: const Icon(Icons.refresh),
          onPressed: _busy ? null : () => _run(() async {}),
        ),
      ],
    ),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        OutlinedButton.icon(
          onPressed: _busy
              ? null
              : () => _run(() async {
                  await _channel.invokeMethod<String>('pickShareFile');
                }),
          icon: const Icon(Icons.file_open_outlined),
          label: const Text('打开分享文稿'),
        ),
        if (_busy) const LinearProgressIndicator(),
        if (_error != null)
          Text(
            _error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        if (!_busy && _error == null && _entries.isEmpty)
          const Padding(
            padding: EdgeInsets.all(12),
            child: Text('暂无分享。也可以从“文件”中打开 .lukshare 文稿。'),
          ),
        for (final item in _entries)
          ListTile(
            title: Text(
              item.error ?? item.preview,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: _busy || item.error != null
                ? null
                : () => _run(() => _review(item)),
            trailing: IconButton(
              tooltip: '标记已处理并移出收件箱',
              icon: const Icon(Icons.done),
              onPressed: _busy
                  ? null
                  : () => _run(
                      () => _channel.invokeMethod<void>('finishShare', item.id),
                    ),
            ),
          ),
      ],
    ),
  );
}
