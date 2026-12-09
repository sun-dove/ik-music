import 'dart:async';

import 'package:flutter/services.dart';

import '../../features/player/data/impulse_audio_capability.dart';
import '../../features/player/data/spatial_audio_capability.dart';

const ikIosEffectsEnabled = bool.fromEnvironment('IK_IOS_EFFECTS');

/// 只在编译能力和真实方法通道均存在时允许均衡器进入待播放状态。
abstract interface class IosEqualizerPlaybackGate {
  Future<bool> supportsIosEqualizer();
}

/// 方法通道总是携带 owner/player，stop 重建原生播放器时不丢失 owner。
class IosEffectsBridge
    implements
        IosEqualizerPlaybackGate,
        SpatialAudioCapable,
        ImpulseAudioCapable,
        ImpulsePresetCapable,
        ImpulseImportCapable {
  IosEffectsBridge(
    Object player, {
    bool enabled = ikIosEffectsEnabled,
    this.channel = const MethodChannel('ik.music/ios.effects'),
    this.verificationTimeout = const Duration(seconds: 4),
    this.pollInterval = const Duration(milliseconds: 80),
  }) : _playerId = enabled ? _readPlayerId(player) : null;

  final MethodChannel channel;
  final String? _playerId;
  final Duration verificationTimeout, pollInterval;
  final String _ownerId =
      'ios-effects-${DateTime.now().microsecondsSinceEpoch}-${_nextOwner++}';
  static int _nextOwner = 0;
  Future<bool>? _registration;
  bool _hasOwner = false;
  bool _disposed = false;
  int _equalizerRequest = DateTime.now().microsecondsSinceEpoch;

  static String? _readPlayerId(Object player) {
    try {
      final value = (player as dynamic).lukMusicPlayerId;
      return value is String && value.isNotEmpty ? value : null;
    } on NoSuchMethodError {
      return null;
    }
  }

  Map<String, Object?> _arguments([Map<String, Object?>? values]) => {
    'ownerId': _ownerId,
    'playerId': _playerId,
    ...?values,
  };

  Future<bool> _register() async {
    if (_disposed || _playerId == null) return false;
    try {
      final registered =
          await channel.invokeMethod<bool>('register', _arguments()) == true;
      _hasOwner = registered;
      if (_disposed || !registered) return false;
      return await channel.invokeMethod<bool>('supports', _arguments()) == true;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<bool> supportsIosEqualizer() {
    if (_disposed) return Future.value(false);
    return _registration ??= _register();
  }

  Future<void> _requireSupport() async {
    if (!await supportsIosEqualizer() || _disposed) {
      throw UnsupportedError('ios_effects');
    }
  }

  Future<void> preparePlayback() async {
    try {
      await supportsIosEqualizer();
    } on PlatformException {
      // 音效通道失败由音效界面报告，保留原声起播。
    }
  }

  Future<void> _apply(
    String effect,
    Map<String, Object?> settings,
    int requestId,
  ) async {
    await _requireSupport();
    await channel.invokeMethod<void>(
      '$effect.apply',
      _arguments({'requestId': requestId, 'settings': settings}),
    );
  }

  Future<Map<String, Object?>> _read(String effect) async {
    await _requireSupport();
    return await channel.invokeMapMethod<String, Object?>(
          '$effect.read',
          _arguments(),
        ) ??
        const {};
  }

  /// 原生处理帧、seek epoch 与能量读回，用于正式音频门及故障诊断。
  Future<Map<String, Object?>> readEqualizerProcessing() => _read('equalizer');

  /// 恢复旧设置只提交控制面，避免歌曲尚未播放时等待 PCM 阻塞起播。
  Future<void> applyEqualizer({
    required bool enabled,
    required List<double> bandGains,
    bool verify = false,
  }) async {
    if (!await supportsIosEqualizer()) {
      if (verify) throw UnsupportedError('equalizer');
      return;
    }
    final request = ++_equalizerRequest;
    await _apply('equalizer', {
      'enabled': enabled,
      'bandGains': bandGains,
    }, request);
    if (!verify) return;
    final deadline = DateTime.now().add(verificationTimeout);
    do {
      if (_disposed || request != _equalizerRequest) {
        throw StateError('均衡器请求已被替换');
      }
      final report = await _read('equalizer');
      final error = report['error'];
      if (error != null) throw StateError(error.toString());
      final sameRequest = _integer(report, 'requestId', -1) == request;
      if (sameRequest &&
          (report['needsPCM'] == false ||
              _integer(report, 'processedFrames') > 0)) {
        return;
      }
      if (!DateTime.now().isBefore(deadline)) break;
      await Future<void>.delayed(pollInterval);
    } while (true);
    throw TimeoutException('尚未收到当前均衡器请求的实际音频处理结果');
  }

  @override
  Future<bool> supportsSpatialAudio() => supportsIosEqualizer();
  @override
  Future<bool> supportsImpulseAudio() => supportsIosEqualizer();
  @override
  Future<bool> supportsImpulsePresets() => supportsIosEqualizer();
  @override
  Future<bool> supportsImpulseImports() => supportsIosEqualizer();

  @override
  Future<void> applySpatialAudio(SpatialSettings settings, int requestId) =>
      _apply('spatial', settings.toMap(), requestId);

  @override
  Future<SpatialProcessingReport> readSpatialAudio() async {
    final report = await _read('spatial');
    return SpatialProcessingReport(
      requestId: _integer(report, 'requestId', -1),
      processedFrames: _integer(report, 'processedFrames'),
      error: report['error'] as String?,
    );
  }

  @override
  Future<void> applyImpulseAudio(ImpulseSettings settings, int requestId) =>
      _apply('impulse', settings.toMap(), requestId);

  @override
  Future<ImpulseProcessingReport> readImpulseAudio() async {
    final report = await _read('impulse');
    return ImpulseProcessingReport(
      requestId: _integer(report, 'requestId', -1),
      processedFrames: _integer(report, 'processedFrames'),
      enabled: report['enabled'] == true,
      sampleRate: _integer(report, 'sampleRate'),
      delayMicroseconds: _integer(report, 'delayMicroseconds'),
      transitioning: report['transitioning'] == true,
      presetId: _integer(report, 'presetId'),
      error: report['error'] as String?,
    );
  }

  @override
  Future<void> importImpulseFile(int presetId, String path) async {
    await _requireSupport();
    try {
      await channel.invokeMethod<void>(
        'impulse.import',
        _arguments({'presetId': presetId, 'path': path}),
      );
    } on PlatformException catch (error) {
      throw FormatException(error.message ?? '脉冲文件导入失败');
    }
  }

  @override
  Future<void> removeImportedImpulse(int presetId) async {
    await _requireSupport();
    await channel.invokeMethod<void>(
      'impulse.remove',
      _arguments({'presetId': presetId}),
    );
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    ++_equalizerRequest;
    final registration = _registration;
    if (registration == null) return;
    try {
      // 即使 dispose 与 register 交错，也释放可能已创建的 owner。
      try {
        await registration;
      } on PlatformException {
        // supports 失败也可能已创建 owner，需要继续释放。
      }
      if (_hasOwner) await channel.invokeMethod<void>('release', _arguments());
    } on MissingPluginException {
      // 普通未注入插件的构建没有待释放的原生会话。
    } on PlatformException catch (error) {
      if (error.code != 'stale_owner') rethrow;
    }
  }

  static int _integer(
    Map<String, Object?> report,
    String key, [
    int fallback = 0,
  ]) => (report[key] as num?)?.toInt() ?? fallback;
}
