import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'ik_impulse_library.dart';
import 'ik_impulse_runtime.dart';
import 'mobile/ik_mobile_scope.dart';

Future<void> showIkImpulseManager(BuildContext context) {
  if (IkMobileScope.isEnabled(context)) {
    return showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const _ImpulseManager(mobile: true),
    );
  }
  return showDialog<void>(
    context: context,
    builder: (_) =>
        const Dialog(child: SizedBox(width: 520, child: _ImpulseManager())),
  );
}

class _ImpulseManager extends ConsumerStatefulWidget {
  const _ImpulseManager({this.mobile = false});

  final bool mobile;

  @override
  ConsumerState<_ImpulseManager> createState() => _ImpulseManagerState();
}

class _ImpulseManagerState extends ConsumerState<_ImpulseManager> {
  bool _busy = false;
  bool _confirmingRemoval = false;
  bool _supportsVpf = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (!widget.mobile && Platform.isWindows) _checkVpfSupport();
  }

  Future<void> _checkVpfSupport() async {
    final supported = await ref
        .read(ikImpulseRuntimeProvider.notifier)
        .supportsVpfImports();
    if (mounted) setState(() => _supportsVpf = supported);
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error is FormatException
              ? error.message
              : error is UnsupportedError
              ? error.message
              : '音效操作未完成，请重试';
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _confirmingRemoval = false;
        });
      }
    }
  }

  Future<void> _import() => _run(() async {
    final actions = ref.read(ikImpulseRuntimeProvider.notifier);
    final library = ref.read(ikImpulseLibraryProvider.notifier);
    final selection = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['wav', 'irs', if (_supportsVpf) 'vpf'],
    );
    final picked = selection?.files.single;
    if (picked == null) return;
    if (picked.path == null) throw const FormatException('无法读取所选音效文件');
    IkImportedImpulse imported;
    if (picked.name.toLowerCase().endsWith('.vpf')) {
      try {
        imported = await library.importVpfFile(
          File(picked.path!),
          picked.name,
          validate: actions.validateVpfImport,
        );
      } on VpfImportException catch (error) {
        if (error.code != 7) rethrow;
        final companion = await FilePicker.pickFiles(
          dialogTitle: '选择 ${picked.name} 配套的脉冲文件',
          type: FileType.custom,
          allowedExtensions: ['wav', 'irs'],
        );
        final impulse = companion?.files.single;
        if (impulse == null) return;
        if (impulse.path == null) throw const FormatException('无法读取配套脉冲文件');
        imported = await library.importVpfFile(
          File(picked.path!),
          picked.name,
          impulse: File(impulse.path!),
          validate: actions.validateVpfImport,
        );
      }
    } else {
      imported = await library.importFile(
        File(picked.path!),
        picked.name,
        validate: actions.validateImport,
      );
    }
    await actions.selectPreset(imported.id);
  });

  Future<void> _addKugou3d() => _run(() async {
    final actions = ref.read(ikImpulseRuntimeProvider.notifier);
    final imported = await ref
        .read(ikImpulseLibraryProvider.notifier)
        .addKugou3d(validate: actions.validateKugou3d);
    await actions.selectPreset(imported.id);
  });

  Future<void> _remove(int id) => _run(() async {
    final preset = ref.read(ikImpulseLibraryProvider).presetById(id);
    if (preset == null) return;
    _confirmingRemoval = true;
    final active = ref.read(ikImpulseRuntimeProvider).desired;
    final title = '移除“${preset.name}”？';
    final message = [
      id >= 0 ||
              ref.read(ikImpulseLibraryProvider).importedById(id)?.bundled ==
                  true
          ? '移除后可通过“恢复内置音效”重新显示。'
          : ref
                    .read(ikImpulseLibraryProvider)
                    .importedById(id)
                    ?.isKugouBuiltin ==
                true
          ? '移除后可通过“添加 3D 丽音”重新加入。'
          : '将删除悦音保存的音效副本。原始文件仍保留在原位置，可再次导入。',
      if (active.enabled && active.presetId == id) '此音效正在启用，移除后会关闭音效。',
    ].join('\n\n');
    List<Widget> buttons(BuildContext confirmation) => [
      TextButton(
        key: const ValueKey('ik-impulse-remove-cancel'),
        onPressed: () => Navigator.pop(confirmation, false),
        child: const Text('取消'),
      ),
      FilledButton(
        key: const ValueKey('ik-impulse-remove-confirm'),
        onPressed: () => Navigator.pop(confirmation, true),
        child: const Text('移除'),
      ),
    ];
    final confirmed = widget.mobile
        ? await showModalBottomSheet<bool>(
            context: context,
            useRootNavigator: true,
            useSafeArea: true,
            isScrollControlled: true,
            showDragHandle: true,
            builder: (sheet) => SafeArea(
              top: false,
              child: SingleChildScrollView(
                key: const ValueKey('ik-impulse-remove-confirmation'),
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(title, style: Theme.of(sheet).textTheme.titleLarge),
                    const SizedBox(height: 8),
                    Text(message),
                    const SizedBox(height: 12),
                    Wrap(
                      alignment: WrapAlignment.end,
                      spacing: 8,
                      children: buttons(sheet),
                    ),
                  ],
                ),
              ),
            ),
          )
        : await showDialog<bool>(
            context: context,
            builder: (dialog) => AlertDialog(
              key: const ValueKey('ik-impulse-remove-confirmation'),
              title: Text(title),
              content: Text(message),
              scrollable: true,
              actions: buttons(dialog),
            ),
          );
    if (!mounted || confirmed != true) return;
    setState(() => _confirmingRemoval = false);
    final actions = ref.read(ikImpulseRuntimeProvider.notifier);
    final library = ref.read(ikImpulseLibraryProvider.notifier);
    await library.remove(id, beforeRemove: () => actions.prepareRemoval(id));
    if (!mounted) return;
    final remaining = ref.read(ikImpulseLibraryProvider).presets;
    final selectedId = ref.read(ikImpulseRuntimeProvider).desired.presetId;
    if (remaining.isNotEmpty &&
        !remaining.any((preset) => preset.id == selectedId)) {
      await actions.selectPreset(remaining.first.id);
    }
  });

  @override
  Widget build(BuildContext context) {
    final library = ref.watch(ikImpulseLibraryProvider);
    final active = ref.watch(ikImpulseRuntimeProvider).desired.presetId;
    final colors = Theme.of(context).colorScheme;
    final maxHeight = MediaQuery.sizeOf(context).height * .78;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, widget.mobile ? 0 : 12, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '管理音效',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.icon(
                  key: const ValueKey('ik-impulse-import'),
                  onPressed: _busy ? null : _import,
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('添加音效'),
                ),
                if (_supportsVpf &&
                    !library.imported.any((item) => item.isKugouBuiltin))
                  TextButton(
                    key: const ValueKey('ik-kugou-3d-add'),
                    onPressed: _busy ? null : _addKugou3d,
                    child: const Text('添加 3D 丽音'),
                  ),
                if (library.hasRemovedBuiltIns)
                  TextButton(
                    key: const ValueKey('ik-impulse-restore'),
                    onPressed: _busy
                        ? null
                        : () => _run(
                            ref
                                .read(ikImpulseLibraryProvider.notifier)
                                .restoreBuiltIns,
                          ),
                    child: const Text('恢复内置音效'),
                  ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                _supportsVpf
                    ? '支持 WAV、IRS、VPF，VPF 与 3D 丽音使用本机酷狗引擎'
                    : '支持 WAV、IRS 音效文件',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            if (_busy && !_confirmingRemoval)
              const LinearProgressIndicator(minHeight: 2),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(_error!, style: TextStyle(color: colors.error)),
              ),
            Flexible(
              child: library.presets.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.symmetric(vertical: 24),
                      child: Text('还没有音效，可以添加文件或恢复内置音效'),
                    )
                  : ListView.separated(
                      shrinkWrap: true,
                      itemCount: library.presets.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final preset = library.presets[index];
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          minTileHeight: 52,
                          title: Text(preset.name),
                          selected: preset.id == active,
                          onTap: _busy
                              ? null
                              : () => _run(
                                  () => ref
                                      .read(ikImpulseRuntimeProvider.notifier)
                                      .selectPreset(preset.id),
                                ),
                          trailing: IconButton(
                            key: ValueKey('ik-impulse-remove-${preset.id}'),
                            tooltip: '移除${preset.name}',
                            onPressed: _busy ? null : () => _remove(preset.id),
                            icon: const Icon(Icons.remove_circle_outline),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
