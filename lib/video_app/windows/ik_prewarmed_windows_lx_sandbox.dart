import 'dart:async';

import '../../l10n/expanded_strings.dart';
import '../lx_source/lx_runtime.dart';
import '../lx_source/lx_source.dart';

/// 只预建一个空白宿主，每次领取后独占使用并在关闭时销毁。
class IkPrewarmedWindowsLxSandbox implements LxSandbox {
  IkPrewarmedWindowsLxSandbox(this.delegate);

  final LxSandbox delegate;
  static int _serial = 0;
  final _sessions = <String, _BlankHost>{};
  final _hosts = <_BlankHost>{};
  _BlankHost? _spare;
  bool _closing = false;
  Future<void>? _shutdown;

  void warmUp() {
    if (_closing || _spare != null) return;
    final host = _spare = _newHost();
    host.ready.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {
        if (identical(_spare, host)) _spare = null;
        return _dispose(host);
      },
    );
  }

  _BlankHost _newHost() {
    final host = _BlankHost('ik-prewarmed-${++_serial}');
    _hosts.add(host);
    host.ready = Future<void>.sync(() => delegate.create(host.internalId))
        .whenComplete(() => host.creationComplete = true);
    return host;
  }

  @override
  Future<void> create(String id) {
    if (_closing) return Future.error(_cancelled);
    final previous = _sessions.remove(id);
    if (previous != null) unawaited(_dispose(previous));
    final host = _spare ?? _newHost();
    _spare = null;
    _sessions[id] = host;
    warmUp();
    return _activate(id, host);
  }

  Future<void> _activate(String id, _BlankHost host) async {
    try {
      await _deliver(host, host.ready);
      if (!identical(_sessions[id], host) || host.closed) throw _cancelled;
    } catch (_) {
      if (identical(_sessions[id], host)) _sessions.remove(id);
      unawaited(_dispose(host));
      rethrow;
    }
  }

  @override
  Future<String> evaluate(String id, String code) {
    final host = _sessions[id];
    if (host == null || host.closed) return Future.error(_cancelled);
    final operation = host.ready.then((_) async {
      if (!identical(_sessions[id], host) || host.closed) throw _cancelled;
      final result = await delegate.evaluate(host.internalId, code);
      if (!identical(_sessions[id], host) || host.closed) throw _cancelled;
      return result;
    });
    return _deliver(host, operation);
  }

  Future<T> _deliver<T>(_BlankHost host, Future<T> operation) => Future.any([
    operation,
    host.cancelled.future.then<T>((_) => throw _cancelled),
  ]);

  @override
  Future<void> close(String id) {
    final host = _sessions.remove(id);
    return host == null ? Future.value() : _dispose(host);
  }

  Future<void> _dispose(_BlankHost host) {
    if (host.closing != null) return host.closing!;
    host.closed = true;
    host.cancelled.complete();
    return host.closing = _closeHost(host);
  }

  Future<void> _closeHost(_BlankHost host) async {
    final creating = !host.creationComplete;
    try {
      await delegate.close(host.internalId);
    } catch (_) {}
    if (creating) {
      try {
        await host.ready;
      } catch (_) {}
      // 部分宿主可能在第一次取消后才完成创建，再关闭一次收回迟到实例。
      try {
        await delegate.close(host.internalId);
      } catch (_) {}
    }
    _hosts.remove(host);
  }

  Future<void> shutdown() {
    _closing = true;
    _spare = null;
    _sessions.clear();
    return _shutdown ??= Future.wait([
      for (final host in _hosts.toList()) _dispose(host),
    ]);
  }

  static const _cancelled = LxSourceException(
    'cancelled',
    ExpandedStrings.cancelOperation,
  );
}

class _BlankHost {
  _BlankHost(this.internalId);

  final String internalId;
  final cancelled = Completer<void>();
  late final Future<void> ready;
  Future<void>? closing;
  bool creationComplete = false;
  bool closed = false;
}
