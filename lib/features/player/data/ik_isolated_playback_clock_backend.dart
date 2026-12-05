import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';

import 'package:media_kit/ffi/ffi.dart';
import 'package:media_kit/generated/libmpv/bindings.dart' as mpv;

import 'ik_playback_clock_backend.dart';

class IkPlaybackClockBatchRequest {
  const IkPlaybackClockBatchRequest({
    required this.handle,
    required this.libraryPath,
    this.expectedUrl,
    this.entryId,
  });

  final int handle;
  final String libraryPath;
  final String? expectedUrl;
  final String? entryId;
}

class IkPlaybackClockBatchResult {
  const IkPlaybackClockBatchResult({
    required this.entryId,
    this.position,
    this.duration,
    this.speed,
    this.paused,
    this.buffering,
    this.seeking,
    this.completed,
    this.idle,
    this.coreIdle,
  });

  final String entryId;
  final Duration? position;
  final Duration? duration;
  final double? speed;
  final bool? paused;
  final bool? buffering;
  final bool? seeking;
  final bool? completed;
  final bool? idle;
  final bool? coreIdle;
}

/// Windows 时钟整批读取在后台执行，dispose 等待所有句柄使用结束。
class IkIsolatedPlaybackClockBackend implements IkPlaybackClockBackend {
  IkIsolatedPlaybackClockBackend({
    required this._getHandle,
    this._libraryPath = 'libmpv-2.dll',
    Future<IkPlaybackClockBatchResult?> Function(IkPlaybackClockBatchRequest)?
    runBatch,
  }) : _runBatch = runBatch ?? runIkPlaybackClockBatch;

  final Future<int> Function() _getHandle;
  final String _libraryPath;
  final Future<IkPlaybackClockBatchResult?> Function(
    IkPlaybackClockBatchRequest,
  )
  _runBatch;
  Future<void> _tail = Future.value();
  bool _disposed = false;

  Future<IkPlaybackClockBatchResult?> _read({
    String? expectedUrl,
    String? entryId,
  }) {
    if (_disposed) return Future.value(null);
    final operation = _tail.then((_) async {
      if (_disposed) return null;
      final handle = await _getHandle();
      if (_disposed || handle == 0) return null;
      final timer = Stopwatch()..start();
      final result = await _runBatch(
        IkPlaybackClockBatchRequest(
          handle: handle,
          libraryPath: _libraryPath,
          expectedUrl: expectedUrl,
          entryId: entryId,
        ),
      );
      if (_disposed ||
          (entryId != null &&
              timer.elapsed > const Duration(milliseconds: 250))) {
        return null;
      }
      return result;
    });
    // 错误仍交给本次调用者，后续采样和销毁继续等待已登记的任务。
    _tail = operation.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return operation;
  }

  @override
  Future<IkPlaybackClockIdentity?> readPlaybackClockIdentity(
    String expectedUrl,
  ) async {
    final result = await _read(expectedUrl: expectedUrl);
    return result == null
        ? null
        : IkPlaybackClockIdentity(owner: this, entryId: result.entryId);
  }

  @override
  Future<IkPlaybackClockReading?> readPlaybackClock(
    IkPlaybackClockIdentity identity,
  ) async {
    if (!identical(identity.owner, this)) return null;
    final result = await _read(entryId: identity.entryId);
    if (result == null ||
        result.entryId != identity.entryId ||
        result.position == null) {
      return null;
    }
    return IkPlaybackClockReading(
      identity: identity,
      position: result.position!,
      duration: result.duration,
      speed: result.speed,
      paused: result.paused,
      buffering: result.buffering,
      seeking: result.seeking,
      completed: result.completed,
      idle: result.idle,
      coreIdle: result.coreIdle,
    );
  }

  Future<void> dispose() {
    _disposed = true;
    return _tail;
  }
}

Future<IkPlaybackClockBatchResult?> runIkPlaybackClockBatch(
  IkPlaybackClockBatchRequest request,
) => Isolate.run(
  () => _readNativeBatch(request),
  debugName: 'ik-playback-clock',
);

Future<IkPlaybackClockBatchResult?> _readNativeBatch(
  IkPlaybackClockBatchRequest request,
) async {
  final api = mpv.MPV(DynamicLibrary.open(request.libraryPath));
  final name = 'ik_playback_clock'.toNativeUtf8();
  Pointer<mpv.mpv_handle> client;
  try {
    client = api.mpv_create_client(
      Pointer<mpv.mpv_handle>.fromAddress(request.handle),
      name.cast(),
    );
  } finally {
    calloc.free(name);
  }
  if (client == nullptr) return null;
  try {
    final reader = IkNativePlaybackClockReader((property) async {
      final name = property.toNativeUtf8();
      var value = nullptr.cast<Int8>();
      try {
        value = api.mpv_get_property_string(client, name.cast());
        return value == nullptr ? '' : value.cast<Utf8>().toDartString();
      } finally {
        if (value != nullptr) api.mpv_free(value.cast());
        calloc.free(name);
      }
    });
    final expectedUrl = request.expectedUrl;
    if (expectedUrl != null) {
      final identity = await reader.readPlaybackClockIdentity(expectedUrl);
      return identity == null
          ? null
          : IkPlaybackClockBatchResult(entryId: identity.entryId);
    }
    final entryId = request.entryId;
    if (entryId == null) return null;
    final reading = await reader.readPlaybackClock(
      IkPlaybackClockIdentity(owner: reader, entryId: entryId),
    );
    if (reading == null) return null;
    return IkPlaybackClockBatchResult(
      entryId: reading.identity.entryId,
      position: reading.position,
      duration: reading.duration,
      speed: reading.speed,
      paused: reading.paused,
      buffering: reading.buffering,
      seeking: reading.seeking,
      completed: reading.completed,
      idle: reading.idle,
      coreIdle: reading.coreIdle,
    );
  } finally {
    api.mpv_destroy(client);
  }
}
