import 'package:flutter/services.dart';

import '../../l10n/source_strings.dart';
import '../../l10n/video_strings.dart';
import '../lx_source/lx_runtime.dart';
import '../lx_source/lx_source.dart';

/// iOS 原生错误保留超时和取消含义；既有运行时及其他平台不受影响。
class IosLxSandbox implements LxSandbox {
  const IosLxSandbox();

  static const _channel = MethodChannel('app.videomusic.player/lx_sandbox');

  Future<T?> _invoke<T>(String method, Map<String, Object> arguments) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on PlatformException catch (error) {
      switch (error.code) {
        case 'timeout':
          throw const LxSourceException('timeout', VideoStrings.lxTimedOut);
        case 'cancelled':
          throw const LxSourceException(
            'cancelled',
            SourceStrings.requestCancelled,
          );
        case 'busy':
          throw const LxSourceException('script', VideoStrings.lxRequestLimit);
        default:
          rethrow;
      }
    }
  }

  @override
  Future<void> create(String id) async {
    await _invoke<void>('create', {'id': id});
  }

  @override
  Future<String> evaluate(String id, String code) async =>
      await _invoke<String>('evaluate', {'id': id, 'code': code}) ?? '';

  @override
  Future<void> close(String id) async {
    await _invoke<void>('close', {'id': id});
  }
}
