import '../../../l10n/ik_impulse_strings.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart' as just_audio;
import 'package:media_kit/media_kit.dart' as media_kit;

import '../../../core/diagnostics/diagnostics_service.dart';
import 'ik_isolated_playback_clock_backend.dart';
import 'ik_playback_clock_backend.dart';
import 'impulse_audio_capability.dart';
import 'player_audio_controller.dart';
import 'spatial_audio_capability.dart';

abstract class MediaKitWindowsBackend {
  bool get playing;
  Duration get position;
  Duration get duration;
  Stream<Duration> get positionStream;
  Stream<Duration> get durationStream;
  Stream<bool> get playingStream;
  Stream<bool> get bufferingStream;
  Stream<bool> get completedStream;
  Stream<Object> get errorStream;

  Future<void> open(String url);
  Future<void> play();
  Future<void> pause();
  Future<void> stop();
  Future<void> seek(Duration position);
  Future<void> setVolume(double volume);
  Future<void> setAudioFilter(String filter);
  Future<void> setSpeed(double speed);
  Future<void> dispose();
}

abstract class VerifiedAudioFilterBackend {
  Future<void> setAudioFilterVerified(String filter);
}

abstract interface class SpatialFilterBackend {
  bool get supportsSpatialFilter;
  Future<SpatialProcessingReport> readSpatialFilter();
}

abstract interface class ImpulseFilterBackend {
  bool get supportsImpulseFilter;
  Future<ImpulseProcessingReport> readImpulseFilter();
}

abstract interface class ImpulsePresetFilterBackend {
  bool get supportsImpulsePresetFilter;
}

abstract interface class ImpulseFilterCommandBackend {
  Future<void> updateImpulseFilter(
    ImpulseSettings settings,
    int requestId,
    String filter,
  );
}

class MediaKitWindowsAudioController
    implements
        PlayerAudioController,
        PlaybackSpeedCapable,
        VerifiedEqualizerCapable,
        SpatialAudioCapable,
        ImpulseAudioCapable,
        ImpulsePresetCapable,
        ImpulseImportCapable,
        VpfImportCapable,
        KugouBuiltinEffectCapable,
        IkPlaybackClockBackend {
  static const _frequencies = [60, 230, 910, 3600, 14000];

  final MediaKitWindowsBackend Function() _backendFactory;
  final _positionController = StreamController<Duration>.broadcast();
  final _durationController = StreamController<Duration?>.broadcast();
  final _playerStateController =
      StreamController<AudioPlaybackState>.broadcast();
  final List<StreamSubscription> _subscriptions = [];
  MediaKitWindowsBackend? _backend;
  bool _playing = false;
  bool _buffering = false;
  bool _completed = false;
  double _volume = 1.0;
  double _playbackSpeed = 1.0;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  SpatialSettings _spatial = const SpatialSettings();
  int _spatialRequest = 0;
  bool _spatialAttached = false;
  ImpulseSettings _impulse = const ImpulseSettings();
  int _impulseRequest = 0;
  bool _impulseAttached = false;
  final Set<int> _importedImpulseIds = {};
  String _equalizer = '';

  MediaKitWindowsAudioController({
    MediaKitWindowsBackend Function()? backendFactory,
  }) : _backendFactory = backendFactory ?? RealMediaKitWindowsBackend.create;

  @visibleForTesting
  static String equalizerFilterForTest({
    required bool enabled,
    required List<double> bandGains,
  }) {
    return _equalizerFilter(enabled: enabled, bandGains: bandGains);
  }

  @override
  bool get playing => _backend?.playing ?? _playing;

  @override
  Duration get position => _backend?.position ?? _position;

  @override
  double get volume => _volume;

  @override
  Stream<Duration> get positionStream => _positionController.stream;

  @override
  Stream<Duration?> get durationStream => _durationController.stream;

  @override
  Stream<AudioPlaybackState> get playerStateStream =>
      _playerStateController.stream;

  @override
  Future<IkPlaybackClockIdentity?> readPlaybackClockIdentity(
    String expectedUrl,
  ) {
    final backend = _backend;
    return backend is IkPlaybackClockBackend
        ? (backend as IkPlaybackClockBackend).readPlaybackClockIdentity(
            expectedUrl,
          )
        : Future.value(null);
  }

  @override
  Future<IkPlaybackClockReading?> readPlaybackClock(
    IkPlaybackClockIdentity identity,
  ) {
    final backend = _backend;
    return backend is IkPlaybackClockBackend
        ? (backend as IkPlaybackClockBackend).readPlaybackClock(identity)
        : Future.value(null);
  }

  @override
  Future<void> setUrl(String url) async {
    final backend = _ensureBackend();
    _completed = false;
    // af-command 只更新当前图。新媒体重建前同步已保存的图选项。
    if (_impulseAttached) {
      await (backend as VerifiedAudioFilterBackend).setAudioFilterVerified(
        _combinedFilter(),
      );
    }
    await backend.open(url);
    await _publishKnownLocalDuration(backend, url);
    _emitPlaybackState();
  }

  @override
  Future<void> play() async {
    final backend = _ensureBackend();
    await backend.play();
    _playing = true;
    _completed = false;
    _emitPlaybackState();
  }

  @override
  Future<void> pause() async {
    final backend = _ensureBackend();
    await backend.pause();
    _playing = false;
    _emitPlaybackState();
  }

  @override
  Future<void> stop() async {
    final backend = _ensureBackend();
    await backend.stop();
    _playing = false;
    _completed = false;
    _position = Duration.zero;
    _emitPlaybackState(processingState: just_audio.ProcessingState.idle);
  }

  @override
  Future<void> seek(Duration position) async {
    final backend = _ensureBackend();
    if (_impulseAttached) {
      await (backend as VerifiedAudioFilterBackend).setAudioFilterVerified(
        _combinedFilter(),
      );
    }
    await backend.seek(position);
    _position = position;
    _positionController.add(position);
  }

  @override
  Future<void> setVolume(double volume) {
    final backend = _ensureBackend();
    _volume = volume.clamp(0.0, 1.0);
    return backend.setVolume(volume.clamp(0.0, 1.0) * 100);
  }

  @override
  Future<void> applyEqualizer({
    required bool enabled,
    required List<double> bandGains,
  }) {
    final backend = _ensureBackend();
    _equalizer = _equalizerFilter(enabled: enabled, bandGains: bandGains);
    if (_impulseAttached) {
      return (backend as VerifiedAudioFilterBackend).setAudioFilterVerified(
        _combinedFilter(),
      );
    }
    if (_spatialAttached) {
      return backend.setAudioFilter(_combinedFilter());
    }
    return backend.setAudioFilter(
      _equalizerFilter(enabled: enabled, bandGains: bandGains),
    );
  }

  @override
  Future<void> applyEqualizerVerified({
    required bool enabled,
    required List<double> bandGains,
  }) {
    final backend = _ensureBackend();
    _equalizer = _equalizerFilter(enabled: enabled, bandGains: bandGains);
    if (_spatialAttached || _impulseAttached) {
      return (backend as VerifiedAudioFilterBackend).setAudioFilterVerified(
        _combinedFilter(),
      );
    }
    if (backend is! VerifiedAudioFilterBackend) {
      throw UnsupportedError('equalizer');
    }
    return (backend as VerifiedAudioFilterBackend).setAudioFilterVerified(
      _equalizerFilter(enabled: enabled, bandGains: bandGains),
    );
  }

  @override
  Future<bool> supportsSpatialAudio() async {
    final backend = _ensureBackend();
    return backend is SpatialFilterBackend &&
        (backend as SpatialFilterBackend).supportsSpatialFilter;
  }

  @override
  Future<void> applySpatialAudio(
    SpatialSettings settings,
    int requestId,
  ) async {
    final backend = _ensureBackend();
    if (!await supportsSpatialAudio() ||
        backend is! VerifiedAudioFilterBackend) {
      throw UnsupportedError('spatial');
    }
    final previous = _spatial;
    final oldRequest = _spatialRequest;
    final wasAttached = _spatialAttached;
    _spatial = settings;
    _spatialRequest = requestId;
    _spatialAttached = true;
    try {
      await (backend as VerifiedAudioFilterBackend).setAudioFilterVerified(
        _combinedFilter(),
      );
    } catch (_) {
      _spatial = previous;
      _spatialRequest = oldRequest;
      _spatialAttached = wasAttached;
      await backend.setAudioFilter(_combinedFilter());
      rethrow;
    }
  }

  @override
  Future<SpatialProcessingReport> readSpatialAudio() async {
    final backend = _ensureBackend();
    if (backend is! SpatialFilterBackend) throw UnsupportedError('spatial');
    return (backend as SpatialFilterBackend).readSpatialFilter();
  }

  @override
  Future<bool> supportsImpulseAudio() async {
    final backend = _ensureBackend();
    return backend is ImpulseFilterBackend &&
        (backend as ImpulseFilterBackend).supportsImpulseFilter;
  }

  @override
  Future<bool> supportsImpulsePresets() async {
    final backend = _backend;
    return backend is ImpulsePresetFilterBackend
        ? (backend as ImpulsePresetFilterBackend).supportsImpulsePresetFilter
        : _nativeImpulsePresetsSupported();
  }

  @override
  Future<bool> supportsImpulseImports() async {
    final backend = _backend;
    if (backend is ImpulseImportCapable) {
      return (backend as ImpulseImportCapable).supportsImpulseImports();
    }
    try {
      return DynamicLibrary.open('libmpv-2.dll')
              .lookupFunction<Int32 Function(), int Function()>(
                'ik_impulse_import_version',
              )() ==
          1;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> importImpulseFile(int presetId, String path) async {
    if (presetId >= 0) throw ArgumentError.value(presetId, 'presetId');
    if (!await supportsImpulseImports()) {
      throw UnsupportedError(IkImpulseStrings.importsUnsupported);
    }
    final backend = _backend;
    if (backend is ImpulseImportCapable) {
      await (backend as ImpulseImportCapable).importImpulseFile(presetId, path);
    } else {
      final code = await compute(_importNativeImpulse, (presetId, path));
      if (code != 0) throw FormatException(impulseImportErrorMessage(code));
    }
    _importedImpulseIds.add(presetId);
  }

  @override
  Future<void> removeImportedImpulse(int presetId) async {
    final backend = _backend;
    if (backend is ImpulseImportCapable) {
      await (backend as ImpulseImportCapable).removeImportedImpulse(presetId);
    } else if (await supportsImpulseImports()) {
      DynamicLibrary.open('libmpv-2.dll')
          .lookupFunction<Void Function(Int32), void Function(int)>(
            'ik_impulse_remove_imported',
          )(presetId);
    }
    _importedImpulseIds.remove(presetId);
  }

  @override
  Future<bool> supportsVpfImports() async {
    final backend = _backend;
    if (backend is VpfImportCapable) {
      return (backend as VpfImportCapable).supportsVpfImports();
    }
    try {
      final library = DynamicLibrary.open('libmpv-2.dll');
      return library.lookupFunction<Int32 Function(), int Function()>(
                'ik_vpf_import_version',
              )() ==
              1 &&
          library.lookupFunction<Int32 Function(), int Function()>(
                'ik_kugou_engine_available',
              )() ==
              1;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> importVpfFile(
    int presetId,
    String path, {
    String? impulsePath,
  }) async {
    if (presetId >= 0) throw ArgumentError.value(presetId, 'presetId');
    if (!await supportsVpfImports()) {
      throw UnsupportedError(IkImpulseStrings.vpfUnsupported);
    }
    final backend = _backend;
    if (backend is VpfImportCapable) {
      await (backend as VpfImportCapable).importVpfFile(
        presetId,
        path,
        impulsePath: impulsePath,
      );
    } else {
      final code = await compute(_importNativeVpf, (
        presetId,
        path,
        impulsePath,
      ));
      if (code != 0) throw VpfImportException(code);
    }
    _importedImpulseIds.add(presetId);
  }

  @override
  Future<void> removeImportedVpf(int presetId) async {
    final backend = _backend;
    if (backend is VpfImportCapable) {
      await (backend as VpfImportCapable).removeImportedVpf(presetId);
    } else {
      final library = DynamicLibrary.open('libmpv-2.dll');
      if (library.providesSymbol('ik_vpf_remove_imported')) {
        library.lookupFunction<Void Function(Int32), void Function(int)>(
          'ik_vpf_remove_imported',
        )(presetId);
      }
    }
    _importedImpulseIds.remove(presetId);
  }

  @override
  Future<void> importKugouBuiltin(int presetId, int effectType) async {
    if (presetId >= 0) throw ArgumentError.value(presetId, 'presetId');
    if (!await supportsVpfImports()) {
      throw UnsupportedError(IkImpulseStrings.kugou3dEngineRequired);
    }
    final backend = _backend;
    if (backend is KugouBuiltinEffectCapable) {
      await (backend as KugouBuiltinEffectCapable).importKugouBuiltin(
        presetId,
        effectType,
      );
    } else {
      final code = await compute(_importNativeKugouBuiltin, (
        presetId,
        effectType,
      ));
      if (code != 0) throw VpfImportException(code);
    }
    _importedImpulseIds.add(presetId);
  }

  @override
  Future<void> applyImpulseAudio(
    ImpulseSettings settings,
    int requestId,
  ) async {
    if (impulsePresetById(settings.presetId).id != settings.presetId &&
        !_importedImpulseIds.contains(settings.presetId)) {
      throw ArgumentError.value(settings.presetId, 'presetId');
    }
    // 默认关闭路径不创建播放器、不写音频图。
    if (!settings.enabled && !_impulseAttached) return;
    final backend = _ensureBackend();
    if (!await supportsImpulseAudio() ||
        backend is! VerifiedAudioFilterBackend) {
      throw UnsupportedError('impulse');
    }
    if (settings.presetId != 0 && !await supportsImpulsePresets()) {
      throw UnsupportedError('impulse_presets');
    }
    final previous = _impulse;
    final previousRequest = _impulseRequest;
    final wasAttached = _impulseAttached;
    _impulse = settings;
    _impulseRequest = requestId;
    _impulseAttached = true;
    try {
      if (wasAttached && backend is ImpulseFilterCommandBackend) {
        await (backend as ImpulseFilterCommandBackend).updateImpulseFilter(
          settings,
          requestId,
          _combinedFilter(),
        );
      } else {
        await (backend as VerifiedAudioFilterBackend).setAudioFilterVerified(
          _combinedFilter(),
        );
      }
    } catch (_) {
      _impulse = previous;
      _impulseRequest = previousRequest;
      _impulseAttached = wasAttached;
      await backend.setAudioFilter(_combinedFilter());
      rethrow;
    }
  }

  @override
  Future<ImpulseProcessingReport> readImpulseAudio() async {
    final backend = _ensureBackend();
    if (backend is! ImpulseFilterBackend) throw UnsupportedError('impulse');
    final report = await (backend as ImpulseFilterBackend).readImpulseFilter();
    // 停止后无音频图时仍可确认已关闭，保留本控制器已保存的非零预设。
    if (_impulse.presetId != 0 &&
        !_impulse.enabled &&
        !backend.playing &&
        backend.duration == Duration.zero &&
        report.sampleRate == 0 &&
        !report.enabled &&
        !report.transitioning &&
        report.error == null) {
      return ImpulseProcessingReport(
        requestId: report.requestId,
        processedFrames: report.processedFrames,
        presetId: _impulse.presetId,
      );
    }
    return report;
  }

  String _combinedFilter() {
    var filter = _equalizer;
    if (_spatialAttached) {
      final eq = _equalizer.isEmpty
          ? ''
          : '${_equalizer.substring(7, _equalizer.length - 1)},';
      filter =
          '@ikspatial:lavfi=[${eq}ikhrtf='
          'enabled=${_spatial.enabled ? 1 : 0}:'
          'strength=${_spatial.strength}:azimuth=${_spatial.azimuth}:'
          'elevation=${_spatial.elevation}:request=$_spatialRequest]';
    }
    if (_impulseAttached) {
      final impulse =
          '@ikimpulse:lavfi=[ikimpulse='
          'enabled=${_impulse.enabled ? 1 : 0}:request=$_impulseRequest'
          '${_impulse.presetId == 0 ? '' : ':preset=${_impulse.presetId}'}]';
      filter = filter.isEmpty ? impulse : '$filter,$impulse';
    }
    return filter;
  }

  @override
  double get playbackSpeed => _playbackSpeed;

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    final backend = _ensureBackend();
    if (_impulseAttached) {
      await (backend as VerifiedAudioFilterBackend).setAudioFilterVerified(
        _combinedFilter(),
      );
    }
    _playbackSpeed = speed;
    await backend.setSpeed(speed);
  }

  @override
  Future<void> dispose() async {
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    await _backend?.dispose();
    _backend = null;
    await _positionController.close();
    await _durationController.close();
    await _playerStateController.close();
  }

  MediaKitWindowsBackend _ensureBackend() {
    final existing = _backend;
    if (existing != null) return existing;
    final backend = _backendFactory();
    _backend = backend;
    _subscriptions
      ..add(
        backend.positionStream.listen((position) {
          _position = position;
          _positionController.add(position);
        }),
      )
      ..add(
        backend.durationStream.listen((duration) {
          _emitDuration(duration);
        }),
      )
      ..add(
        backend.playingStream.listen((playing) {
          _playing = playing;
          if (playing) {
            _completed = false;
            _buffering = false;
          }
          _emitPlaybackState();
        }),
      )
      ..add(
        backend.bufferingStream.listen((buffering) {
          _buffering = buffering;
          _emitPlaybackState();
        }),
      )
      ..add(
        backend.completedStream.listen((completed) {
          _completed = completed;
          if (completed) {
            _playing = false;
            _buffering = false;
          }
          _emitPlaybackState();
        }),
      );
    _subscriptions.add(
      backend.errorStream.listen((error) {
        _playing = false;
        _buffering = false;
        _completed = false;
        if (!_playerStateController.isClosed) {
          _playerStateController.addError(error);
        }
        _emitPlaybackState(processingState: just_audio.ProcessingState.idle);
      }),
    );
    return backend;
  }

  Future<void> _publishKnownLocalDuration(
    MediaKitWindowsBackend backend,
    String url,
  ) async {
    if (_localFilePathFromUrl(url) == null) return;

    final immediate = backend.duration;
    if (immediate > Duration.zero) {
      _emitDuration(immediate);
      return;
    }

    try {
      final duration = await backend.durationStream
          .firstWhere((value) => value > Duration.zero)
          .timeout(
            const Duration(seconds: 2),
            onTimeout: () => backend.duration,
          );
      if (duration > Duration.zero) {
        _emitDuration(duration);
      }
    } catch (_) {
      final current = backend.duration;
      if (current > Duration.zero) {
        _emitDuration(current);
      }
    }
  }

  void _emitDuration(Duration duration) {
    if (_durationController.isClosed || _duration == duration) return;
    _duration = duration;
    _durationController.add(duration);
  }

  void _emitPlaybackState({just_audio.ProcessingState? processingState}) {
    if (_playerStateController.isClosed) return;
    _playerStateController.add(
      AudioPlaybackState(
        playing: _playing,
        processingState:
            processingState ??
            (_completed
                ? just_audio.ProcessingState.completed
                : _buffering
                ? just_audio.ProcessingState.buffering
                : just_audio.ProcessingState.ready),
      ),
    );
  }

  static String _equalizerFilter({
    required bool enabled,
    required List<double> bandGains,
  }) {
    if (!enabled) return '';
    final gains = List<double>.generate(_frequencies.length, (index) {
      final value = index < bandGains.length ? bandGains[index] : 0;
      return value.clamp(-12.0, 12.0).toDouble();
    });
    if (gains.every((gain) => gain.abs() < 0.01)) return '';
    final filters = <String>[
      for (var i = 0; i < _frequencies.length; i++)
        'equalizer=f=${_frequencies[i]}:t=q:w=1:g=${_formatDb(gains[i])}',
    ];
    final maxPositiveGain = gains.fold<double>(0, max);
    if (maxPositiveGain > 0) {
      filters.add('volume=-${_formatDb(maxPositiveGain)}dB');
    }
    return 'lavfi=[${filters.join(',')}]';
  }

  static String _formatDb(double value) {
    final rounded = value.roundToDouble();
    if ((value - rounded).abs() < 0.01) {
      return rounded.toInt().toString();
    }
    return value.toStringAsFixed(1);
  }
}

class RealMediaKitWindowsBackend
    implements
        MediaKitWindowsBackend,
        VerifiedAudioFilterBackend,
        SpatialFilterBackend,
        ImpulseFilterBackend,
        ImpulsePresetFilterBackend,
        ImpulseFilterCommandBackend,
        IkPlaybackClockBackend {
  final media_kit.Player _player;
  late final IkIsolatedPlaybackClockBackend _playbackClockReader =
      IkIsolatedPlaybackClockBackend(
        getHandle: () async {
          final platform = _player.platform;
          return platform is media_kit.NativePlayer ? await platform.handle : 0;
        },
      );
  StreamSubscription<media_kit.PlayerLog>? _filterLogSubscription;
  String? _filterFailure;
  bool _spatialFilterEnabled = false;
  int _spatialNativeRequest = -1;
  bool _impulseFilterAttached = false;
  int _impulseNativeRequest = -1;
  bool _impulseDesiredEnabled = false;
  int _impulseNativePreset = 0;

  @override
  bool get supportsSpatialFilter {
    try {
      return DynamicLibrary.open('libmpv-2.dll')
              .lookupFunction<Int32 Function(), int Function()>(
                'ik_spatial_abi_version',
              )() ==
          1;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<SpatialProcessingReport> readSpatialFilter() async {
    final platform = _player.platform;
    if (platform is! media_kit.NativePlayer) throw UnsupportedError('spatial');
    final frames = DynamicLibrary.open('libmpv-2.dll')
        .lookupFunction<Int64 Function(Int64), int Function(int)>(
          'ik_spatial_processed_frames',
        )(_spatialNativeRequest);
    return SpatialProcessingReport(
      requestId: _spatialNativeRequest,
      processedFrames: frames,
      error: _filterFailure,
    );
  }

  @override
  bool get supportsImpulseFilter {
    try {
      return DynamicLibrary.open('libmpv-2.dll')
              .lookupFunction<Int32 Function(), int Function()>(
                'ik_impulse_abi_version',
              )() ==
          1;
    } catch (_) {
      return false;
    }
  }

  @override
  bool get supportsImpulsePresetFilter => _nativeImpulsePresetsSupported();

  @override
  Future<ImpulseProcessingReport> readImpulseFilter() async {
    final library = DynamicLibrary.open('libmpv-2.dll');
    int read(String name) =>
        library.lookupFunction<Int64 Function(Int64), int Function(int)>(
          'ik_impulse_report_$name',
        )(_impulseNativeRequest);
    final error = read('error');
    final sampleRate = read('sample_rate');
    final idleAndDisabled =
        !_impulseDesiredEnabled &&
        !_player.state.playing &&
        _player.state.duration == Duration.zero;
    return ImpulseProcessingReport(
      requestId:
          sampleRate > 0 ||
              idleAndDisabled ||
              error != 0 ||
              _filterFailure != null
          ? _impulseNativeRequest
          : -1,
      processedFrames: read('frames'),
      enabled: read('enabled') != 0,
      transitioning: read('transitioning') != 0,
      presetId: supportsImpulsePresetFilter ? read('preset') : 0,
      sampleRate: sampleRate,
      delayMicroseconds: read('delay_microseconds'),
      error: _filterFailure ?? (error == 0 ? null : 'impulse_native_$error'),
    );
  }

  @override
  Future<void> updateImpulseFilter(
    ImpulseSettings settings,
    int requestId,
    String filter,
  ) async {
    final platform = _player.platform;
    if (platform is! media_kit.NativePlayer) throw UnsupportedError('impulse');
    if (!_player.state.playing && _player.state.duration == Duration.zero) {
      await setAudioFilterVerified(filter);
      return;
    }
    _filterFailure = null;
    if (settings.presetId != _impulseNativePreset) {
      await platform.command(['af-command', 'ikimpulse', 'enabled', '0']);
      final report = await readImpulseFilter();
      if (report.enabled || report.transitioning) {
        throw StateError('impulse_preset_switch_pending');
      }
      await platform.command([
        'af-command',
        'ikimpulse',
        'preset',
        '${settings.presetId}',
      ]);
      _impulseNativePreset = settings.presetId;
    }
    await platform.command([
      'af-command',
      'ikimpulse',
      'enabled',
      settings.enabled ? '1' : '0',
    ]);
    await platform.command([
      'af-command',
      'ikimpulse',
      'request',
      '$requestId',
    ]);
    _impulseNativeRequest = requestId;
    _impulseDesiredEnabled = settings.enabled;
  }

  RealMediaKitWindowsBackend._(this._player);

  static RealMediaKitWindowsBackend create() {
    media_kit.MediaKit.ensureInitialized();
    return RealMediaKitWindowsBackend._(media_kit.Player());
  }

  @override
  bool get playing => _player.state.playing;

  @override
  Duration get position => _player.state.position;

  @override
  Duration get duration => _player.state.duration;

  @override
  Stream<Duration> get positionStream => _player.stream.position;

  @override
  Stream<Duration> get durationStream => _player.stream.duration;

  @override
  Stream<bool> get playingStream => _player.stream.playing;

  @override
  Stream<bool> get bufferingStream => _player.stream.buffering;

  @override
  Stream<bool> get completedStream => _player.stream.completed;

  @override
  Stream<Object> get errorStream => _player.stream.error;

  @override
  Future<IkPlaybackClockIdentity?> readPlaybackClockIdentity(
    String expectedUrl,
  ) => _playbackClockReader.readPlaybackClockIdentity(expectedUrl);

  @override
  Future<IkPlaybackClockReading?> readPlaybackClock(
    IkPlaybackClockIdentity identity,
  ) => _playbackClockReader.readPlaybackClock(identity);

  @override
  Future<void> open(String url) async {
    final path = _localFilePathFromUrl(url);
    if (path != null && !File(path).existsSync()) {
      throw StateError('Local music file not found: $path');
    }
    _filterFailure = null;
    await _player.open(media_kit.Media(url), play: false);
  }

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> stop() => _player.stop();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> setVolume(double volume) => _player.setVolume(volume);

  @override
  Future<void> setAudioFilter(String filter) async {
    if (_impulseFilterAttached || filter.contains('@ikimpulse:')) {
      await setAudioFilterVerified(filter);
      return;
    }
    final platform = _player.platform;
    if (platform is media_kit.NativePlayer) {
      await platform.setProperty('af', filter);
      return;
    }
    // W2-B (a)：Windows 的均衡器走 libmpv 的 `af` 滤镜，而 `setProperty` 只有
    // `NativePlayer` 支持；其它实现下这里以前是**静默 no-op** —— 用户以为均衡器
    // 坏了却没有任何线索。本波只加诊断、**不修后端**（改 media_kit 后端风险更大，
    // 且 Windows 不是本波重点）。空 filter（关闭 EQ）不算"静默失效"，不记。
    if (filter.trim().isEmpty) return;
    DiagnosticsService.instance.record(
      'player',
      'windows_equalizer_unsupported',
      data: {
        'filter': filter,
        'player_platform': platform.runtimeType.toString(),
      },
    );
  }

  @override
  Future<void> setAudioFilterVerified(String filter) async {
    final platform = _player.platform;
    if (platform is! media_kit.NativePlayer) {
      throw UnsupportedError('equalizer');
    }
    _spatialFilterEnabled = filter.contains('@ikspatial:');
    _impulseFilterAttached = filter.contains('@ikimpulse:');
    _impulseDesiredEnabled = filter.contains('ikimpulse=enabled=1:');
    _impulseNativePreset =
        int.tryParse(
          RegExp(r'ikimpulse=[^\]]*preset=(-?\d+)')
                  .firstMatch(filter)
                  ?.group(1) ??
              '',
        ) ??
        0;
    _spatialNativeRequest =
        int.tryParse(
          RegExp(r'ikhrtf=[^\]]*request=(\d+)').firstMatch(filter)?.group(1) ??
              '',
        ) ??
        -1;
    _impulseNativeRequest =
        int.tryParse(
          RegExp(r'ikimpulse=[^\]]*request=(\d+)')
                  .firstMatch(filter)
                  ?.group(1) ??
              '',
        ) ??
        -1;
    _filterFailure = null;
    if (_spatialFilterEnabled || _impulseFilterAttached) {
      _filterLogSubscription ??= _player.stream.log.listen((log) {
        final text = log.text.toLowerCase();
        if ((_spatialFilterEnabled || _impulseFilterAttached) &&
            (text.contains('failed to configure the filter') ||
                text.contains('no such filter') ||
                text.contains('disabling filter'))) {
          _filterFailure = 'graph_rejected';
        }
      });
    }
    await platform.setProperty('af', filter);
  }

  @override
  Future<void> setSpeed(double speed) => _player.setRate(speed);

  @override
  Future<void> dispose() async {
    await _playbackClockReader.dispose();
    await _filterLogSubscription?.cancel();
    await _player.dispose();
  }
}

bool _nativeImpulsePresetsSupported() {
  try {
    return DynamicLibrary.open('libmpv-2.dll')
            .lookupFunction<Int32 Function(), int Function()>(
              'ik_impulse_preset_count',
            )() ==
        impulsePresets.length;
  } catch (_) {
    return false;
  }
}

int _importNativeImpulse((int, String) input) {
  final (presetId, path) = input;
  final kernel = DynamicLibrary.open('kernel32.dll');
  final allocate = kernel
      .lookupFunction<
        Pointer<Void> Function(Uint32, IntPtr),
        Pointer<Void> Function(int, int)
      >('LocalAlloc');
  final release = kernel
      .lookupFunction<
        Pointer<Void> Function(Pointer<Void>),
        Pointer<Void> Function(Pointer<Void>)
      >('LocalFree');
  final bytes = utf8.encode(path);
  final pointer = allocate(0x40, bytes.length + 1).cast<Uint8>();
  if (pointer == nullptr) return 6;
  try {
    pointer.asTypedList(bytes.length).setAll(0, bytes);
    return DynamicLibrary.open('libmpv-2.dll').lookupFunction<
      Int32 Function(Int32, Pointer<Uint8>),
      int Function(int, Pointer<Uint8>)
    >('ik_impulse_import_file')(presetId, pointer);
  } finally {
    release(pointer.cast<Void>());
  }
}

int _importNativeVpf((int, String, String?) input) {
  final (presetId, path, impulsePath) = input;
  final kernel = DynamicLibrary.open('kernel32.dll');
  final allocate = kernel
      .lookupFunction<
        Pointer<Void> Function(Uint32, IntPtr),
        Pointer<Void> Function(int, int)
      >('LocalAlloc');
  final release = kernel
      .lookupFunction<
        Pointer<Void> Function(Pointer<Void>),
        Pointer<Void> Function(Pointer<Void>)
      >('LocalFree');
  final pathBytes = utf8.encode(path);
  final impulseBytes = impulsePath == null ? null : utf8.encode(impulsePath);
  final length = pathBytes.length + 1 + (impulseBytes?.length ?? 0) + 1;
  final memory = allocate(0x40, length).cast<Uint8>();
  if (memory == nullptr) return 4;
  try {
    memory.asTypedList(length).setAll(0, pathBytes);
    var impulsePointer = nullptr.cast<Uint8>();
    if (impulseBytes != null) {
      impulsePointer = memory + pathBytes.length + 1;
      impulsePointer.asTypedList(impulseBytes.length).setAll(0, impulseBytes);
    }
    return DynamicLibrary.open('libmpv-2.dll').lookupFunction<
      Int32 Function(Int32, Pointer<Uint8>, Pointer<Uint8>),
      int Function(int, Pointer<Uint8>, Pointer<Uint8>)
    >('ik_vpf_import_file')(presetId, memory, impulsePointer);
  } finally {
    release(memory.cast<Void>());
  }
}

int _importNativeKugouBuiltin((int, int) input) =>
    DynamicLibrary.open('libmpv-2.dll')
        .lookupFunction<Int32 Function(Int32, Int32), int Function(int, int)>(
          'ik_kugou_import_builtin',
        )(input.$1, input.$2);

String? _localFilePathFromUrl(String url) {
  if (url.startsWith(RegExp(r'^[a-zA-Z]:[\\/]')) || url.startsWith(r'\\')) {
    return url;
  }
  final uri = Uri.tryParse(url);
  if (uri == null || uri.scheme != 'file') return null;
  try {
    return uri.toFilePath(windows: Platform.isWindows);
  } catch (_) {
    return null;
  }
}
