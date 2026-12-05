import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../../features/player/data/impulse_audio_capability.dart';
import '../../features/player/presentation/providers/player_provider.dart';
import '../../l10n/ik_impulse_strings.dart';
import 'ik_impulse_library.dart';

export '../../features/player/data/impulse_audio_capability.dart';

const ikClearImpulsePreviewEnabled = bool.fromEnvironment(
  'IK_CLEAR_IMPULSE_PREVIEW',
);

enum IkImpulseStatus { off, waiting, applying, active, unsupported, failed }

class IkImpulseState {
  const IkImpulseState({
    this.desired = const ImpulseSettings(),
    this.effective = const ImpulseSettings(),
    this.status = IkImpulseStatus.off,
    this.message = '',
    this.canEnable = true,
    this.processedFrames = 0,
    this.effectiveDelay = Duration.zero,
    this.transitioning = false,
    this.presetsSupported = false,
  });

  final ImpulseSettings desired, effective;
  final IkImpulseStatus status;
  final String message;
  final bool canEnable, transitioning, presetsSupported;
  final int processedFrames;
  final Duration effectiveDelay;
}

final ikImpulseRuntimeProvider =
    StateNotifierProvider<IkImpulseCoordinator, IkImpulseState>((ref) {
      final player = ref.read(playerProvider.notifier);
      final box = Hive.isBoxOpen('settings') ? Hive.box('settings') : null;
      final library = ref.read(ikImpulseLibraryProvider.notifier);
      final coordinator = IkImpulseCoordinator(
        capability: () => player.impulseAudioCapability,
        initial: ImpulseSettings.fromLibraryMap(
          box?.get('ik.impulse.v1'),
          (id) => ref.read(ikImpulseLibraryProvider).importedById(id) != null,
        ),
        presetLookup: (id) => ref.read(ikImpulseLibraryProvider).presetById(id),
        importedFilePath: library.filePath,
        importedFormat: (id) =>
            ref.read(ikImpulseLibraryProvider).importedById(id)?.format,
        importedVpfImpulsePath: library.vpfImpulsePath,
        save: (settings) async {
          final store = box ?? await Hive.openBox('settings');
          await store.put('ik.impulse.v1', settings.toMap());
        },
      );
      unawaited(Future<void>.microtask(coordinator.initialize));
      return coordinator;
    });

class IkImpulseCoordinator extends StateNotifier<IkImpulseState> {
  IkImpulseCoordinator({
    required this.capability,
    required this.initial,
    required this.save,
    this.pollAutomatically = true,
    this.presetLookup,
    this.importedFilePath,
    this.importedFormat,
    this.importedVpfImpulsePath,
  }) : super(IkImpulseState(desired: initial));

  final ImpulseAudioCapable? Function() capability;
  final ImpulseSettings initial;
  final Future<void> Function(ImpulseSettings) save;
  final bool pollAutomatically;
  final ImpulsePreset? Function(int)? presetLookup;
  final Future<String?> Function(int)? importedFilePath;
  final String? Function(int)? importedFormat;
  final Future<String?> Function(int)? importedVpfImpulsePath;
  ImpulseAudioCapable? _backend;
  Timer? _timer;
  Future<void> _pending = Future.value();
  int _request = DateTime.now().microsecondsSinceEpoch;
  int _intent = 0;
  bool _initialized = false;
  bool _applying = false;
  bool _refreshing = false;
  bool _bypassPending = false;
  bool _presetsSupported = false;
  bool _hasCommand = false;
  bool _switchPending = false;
  bool _switchPersist = true;
  ImpulseSettings _commanded = const ImpulseSettings();
  Future<void>? _checkingSupport;
  String? _failure;
  final _retiredImports = <int>{};
  final _retiredVpfImports = <int>{};
  Future<void> _importValidation = Future.value();

  ImpulsePreset? _preset(int id) => presetLookup != null
      ? presetLookup!(id)
      : impulsePresets.where((preset) => preset.id == id).firstOrNull;

  String _presetName(int id) =>
      _preset(id)?.name ?? IkImpulseStrings.importedName;

  Future<void> validateImport(String path) {
    final operation = _importValidation.then((_) async {
      final backend = capability();
      if (backend is! ImpulseImportCapable ||
          !await (backend as ImpulseImportCapable).supportsImpulseImports()) {
        throw UnsupportedError(IkImpulseStrings.importRequiresPreview);
      }
      const validationId = -2147483647;
      final imports = backend as ImpulseImportCapable;
      try {
        await imports.importImpulseFile(validationId, path);
      } finally {
        await imports.removeImportedImpulse(validationId);
      }
    });
    _importValidation = operation.catchError((Object _) {});
    return operation;
  }

  Future<bool> supportsVpfImports() async {
    final backend = capability();
    try {
      return backend is VpfImportCapable &&
          await (backend as VpfImportCapable).supportsVpfImports();
    } catch (_) {
      return false;
    }
  }

  Future<void> validateVpfImport(String path, String? impulsePath) {
    final operation = _importValidation.then((_) async {
      final backend = capability();
      if (backend is! VpfImportCapable ||
          !await (backend as VpfImportCapable).supportsVpfImports()) {
        throw UnsupportedError(IkImpulseStrings.vpfEngineRequired);
      }
      const validationId = -2147483647;
      final imports = backend as VpfImportCapable;
      try {
        await imports.importVpfFile(
          validationId,
          path,
          impulsePath: impulsePath,
        );
      } finally {
        await imports.removeImportedVpf(validationId);
      }
    });
    _importValidation = operation.catchError((Object _) {});
    return operation;
  }

  Future<void> validateKugou3d() {
    final operation = _importValidation.then((_) async {
      final backend = capability();
      if (backend is! KugouBuiltinEffectCapable ||
          backend is! VpfImportCapable ||
          !await supportsVpfImports()) {
        throw UnsupportedError(IkImpulseStrings.kugou3dEngineRequired);
      }
      const validationId = -2147483647;
      try {
        await (backend as KugouBuiltinEffectCapable).importKugouBuiltin(
          validationId,
          1,
        );
      } finally {
        await (backend as VpfImportCapable).removeImportedVpf(validationId);
      }
    });
    _importValidation = operation.catchError((Object _) {});
    return operation;
  }

  Future<void> prepareRemoval(int id) async {
    if (state.desired.presetId == id) {
      await _queue(const ImpulseSettings());
      if (state.status == IkImpulseStatus.failed ||
          state.desired.presetId == id && state.desired.enabled) {
        throw StateError(IkImpulseStrings.disableFailed);
      }
    }
    if (id < 0) {
      _retiredImports.add(id);
      if ({'vpf', 'kugou3d'}.contains(importedFormat?.call(id))) {
        _retiredVpfImports.add(id);
      }
      await _releaseRetiredImports();
    }
  }

  Future<void> _releaseRetiredImports() async {
    final backend = _backend;
    if (backend == null) return;
    for (final id in _retiredImports.toList()) {
      if (_hasCommand && id == _commanded.presetId) continue;
      if (_retiredVpfImports.contains(id)) {
        if (backend is! VpfImportCapable) continue;
        await (backend as VpfImportCapable).removeImportedVpf(id);
        _retiredVpfImports.remove(id);
      } else {
        if (backend is! ImpulseImportCapable) continue;
        await (backend as ImpulseImportCapable).removeImportedImpulse(id);
      }
      _retiredImports.remove(id);
    }
  }

  Future<void> initialize() async {
    if (!mounted || _initialized) return;
    _initialized = true;
    // 首次关闭不访问 capability，保持播放器和原生音频链的惰性初始化。
    if (initial.enabled && _intent == 0) {
      await _queue(initial, persist: false);
    }
  }

  Future<void> setEnabled(bool enabled) =>
      _queue(state.desired.copyWith(enabled: enabled));

  Future<void> selectPreset(int presetId) =>
      _queue(state.desired.copyWith(presetId: presetId));

  /// 音效界面打开时才发现目录，应用默认关闭启动仍保持惰性。
  Future<void> checkPresetSupport() => _checkingSupport ??=
      _checkPresetSupport().whenComplete(() => _checkingSupport = null);

  Future<void> _checkPresetSupport() async {
    if (!mounted) return;
    final supported = await _supportsPresets(capability());
    if (!mounted) return;
    _presetsSupported = supported;
    state = IkImpulseState(
      desired: state.desired,
      effective: state.effective,
      status: state.status,
      message: state.message,
      canEnable: state.canEnable,
      processedFrames: state.processedFrames,
      effectiveDelay: state.effectiveDelay,
      transitioning: state.transitioning,
      presetsSupported: supported,
    );
  }

  Future<bool> _supportsPresets(ImpulseAudioCapable? backend) async {
    if (backend is! ImpulsePresetCapable) return false;
    try {
      return await (backend as ImpulsePresetCapable).supportsImpulsePresets();
    } catch (_) {
      return false;
    }
  }

  Future<void> retry() => _queue(state.desired);

  Future<void> _queue(
    ImpulseSettings desired, {
    bool persist = true,
    bool rebuilt = false,
  }) {
    if (!mounted) return Future.value();
    final intent = ++_intent;
    _failure = null;
    _bypassPending = false;
    state = IkImpulseState(
      desired: desired,
      effective: rebuilt ? const ImpulseSettings() : state.effective,
      effectiveDelay: rebuilt ? Duration.zero : state.effectiveDelay,
      status: IkImpulseStatus.applying,
      canEnable: state.canEnable,
      presetsSupported: _presetsSupported,
    );
    final operation = _pending.then(
      (_) => _apply(desired, intent, persist: persist),
    );
    _pending = operation.catchError((Object _) {});
    return operation;
  }

  Future<void> _apply(
    ImpulseSettings desired,
    int intent, {
    required bool persist,
    bool bypassConfirmed = false,
  }) async {
    if (!mounted || intent != _intent) return;
    _applying = true;
    ImpulseAudioCapable? backend;
    try {
      if (_preset(desired.presetId) == null) {
        throw ArgumentError.value(desired.presetId, 'presetId');
      }
      if (!desired.enabled && _backend == null) {
        if (desired.presetId != 0) {
          _presetsSupported = await _supportsPresets(capability());
          if (!_presetsSupported) {
            throw UnsupportedError(IkImpulseStrings.presetUnsupported);
          }
        }
        if (persist) await save(desired);
        if (!mounted || intent != _intent) return;
        state = IkImpulseState(
          desired: desired,
          presetsSupported: _presetsSupported,
        );
        return;
      }
      backend = capability();
      final supported = backend != null && await backend.supportsImpulseAudio();
      if (!mounted || intent != _intent) return;
      if (!supported) {
        if (!desired.enabled) {
          if (persist) await save(desired);
          if (!mounted || intent != _intent) return;
          _backend = null;
          _hasCommand = false;
          _switchPending = false;
          state = IkImpulseState(
            desired: desired,
            presetsSupported: _presetsSupported,
          );
          return;
        }
        state = IkImpulseState(
          desired: desired,
          status: IkImpulseStatus.unsupported,
          message: IkImpulseStrings.unsupported,
          canEnable: false,
          presetsSupported: _presetsSupported,
        );
        return;
      }
      _presetsSupported = await _supportsPresets(backend);
      if (!mounted || intent != _intent) return;
      if (desired.presetId != 0 && !_presetsSupported) {
        throw UnsupportedError(IkImpulseStrings.presetUnsupported);
      }
      if (!identical(_backend, backend)) {
        _hasCommand = false;
        _switchPending = false;
      }
      _backend = backend;

      if (desired.presetId < 0 && desired.enabled) {
        final format = importedFormat?.call(desired.presetId);
        if (format == 'kugou3d') {
          if (backend is! KugouBuiltinEffectCapable ||
              !await supportsVpfImports()) {
            throw UnsupportedError(IkImpulseStrings.kugou3dEngineRequired);
          }
          await (backend as KugouBuiltinEffectCapable).importKugouBuiltin(
            desired.presetId,
            1,
          );
        } else if (format == 'vpf') {
          if (backend is! VpfImportCapable ||
              !await (backend as VpfImportCapable).supportsVpfImports()) {
            throw UnsupportedError(IkImpulseStrings.vpfEngineRequired);
          }
          final path = await importedFilePath?.call(desired.presetId);
          if (path == null) {
            throw const FormatException(IkImpulseStrings.importedFileMissing);
          }
          await (backend as VpfImportCapable).importVpfFile(
            desired.presetId,
            path,
            impulsePath: await importedVpfImpulsePath?.call(desired.presetId),
          );
        } else {
          if (backend is! ImpulseImportCapable ||
              !await (backend as ImpulseImportCapable)
                  .supportsImpulseImports()) {
            throw UnsupportedError(IkImpulseStrings.importsUnsupported);
          }
          final path = await importedFilePath?.call(desired.presetId);
          if (path == null) {
            throw const FormatException(IkImpulseStrings.importedFileMissing);
          }
          await (backend as ImpulseImportCapable).importImpulseFile(
            desired.presetId,
            path,
          );
        }
        if (!mounted || intent != _intent) return;
      }

      if (desired.enabled &&
          _hasCommand &&
          desired.presetId != _commanded.presetId &&
          !bypassConfirmed) {
        if (!_switchPending) {
          final disabled = _commanded.copyWith(enabled: false);
          await backend.applyImpulseAudio(disabled, ++_request);
          _commanded = disabled;
          _switchPending = true;
        }
        if (!mounted || intent != _intent) return;
        _switchPersist = persist;
        state = IkImpulseState(
          desired: desired,
          effective: state.effective,
          effectiveDelay: state.effectiveDelay,
          status: IkImpulseStatus.waiting,
          message: IkImpulseStrings.switchingPreset,
          transitioning: true,
          presetsSupported: _presetsSupported,
        );
        return;
      }

      // 关闭可立即取消待切换意图，原核结束淡出后由轮询确认。
      final applied = !desired.enabled && _hasCommand
          ? _commanded.copyWith(enabled: false)
          : desired;
      _switchPending = false;
      final request = ++_request;
      await backend.applyImpulseAudio(applied, request);
      _commanded = applied;
      _hasCommand = true;
      await _releaseRetiredImports();
      if (!mounted || intent != _intent) return;
      if (persist) await save(desired);
      if (!mounted || intent != _intent) return;
      state = IkImpulseState(
        desired: desired,
        effective: state.effective,
        effectiveDelay: state.effectiveDelay,
        status: IkImpulseStatus.waiting,
        message: IkImpulseStrings.waiting,
        presetsSupported: _presetsSupported,
      );
    } catch (error) {
      if (mounted && intent == _intent) {
        await _fail(error, backend ?? _backend, intent);
      }
    } finally {
      _applying = false;
      _syncPolling();
    }
  }

  Future<void> refresh() async {
    if (!mounted || _refreshing || _applying || !_needsPolling) return;
    _refreshing = true;
    final intent = _intent;
    final request = _request;
    try {
      final backend = capability();
      if (!identical(backend, _backend)) {
        if (state.desired.enabled && _failure == null) {
          await _queue(
            state.desired,
            persist: _switchPending && _switchPersist,
            rebuilt: true,
          );
        } else {
          _bypassPending = false;
          _switchPending = false;
          _hasCommand = false;
          state = IkImpulseState(
            desired: state.desired,
            status: _failure == null
                ? IkImpulseStatus.off
                : IkImpulseStatus.failed,
            message: _failure == null ? '' : _bypassComplete,
            presetsSupported: _presetsSupported,
          );
        }
        return;
      }
      if (backend == null) return;
      final report = await backend.readImpulseAudio();
      if (!mounted || intent != _intent || request != _request) return;
      if (report.requestId == request && report.error != null) {
        throw StateError(report.error!);
      }
      if (report.requestId != request ||
          report.presetId != _commanded.presetId) {
        state = IkImpulseState(
          desired: state.desired,
          status: _failure == null
              ? IkImpulseStatus.waiting
              : IkImpulseStatus.failed,
          message: _failure == null
              ? IkImpulseStrings.waiting
              : IkImpulseStrings.bypassPending(_failure!),
          presetsSupported: _presetsSupported,
        );
        return;
      }
      if (_failure != null) {
        _bypassPending = report.enabled || report.transitioning;
        state = IkImpulseState(
          desired: state.desired,
          status: IkImpulseStatus.failed,
          message: _bypassPending
              ? IkImpulseStrings.bypassPending(_failure!)
              : _bypassComplete,
          presetsSupported: _presetsSupported,
        );
        return;
      }
      if (_switchPending) {
        if (!report.enabled && !report.transitioning) {
          state = IkImpulseState(
            desired: state.desired,
            status: IkImpulseStatus.applying,
            presetsSupported: _presetsSupported,
          );
          final operation = _pending.then(
            (_) => _apply(
              state.desired,
              intent,
              persist: _switchPersist,
              bypassConfirmed: true,
            ),
          );
          _pending = operation.catchError((Object _) {});
          await operation;
        } else {
          state = IkImpulseState(
            desired: state.desired,
            effective: state.effective,
            effectiveDelay: state.effectiveDelay,
            status: IkImpulseStatus.waiting,
            message: IkImpulseStrings.switchingPreset,
            transitioning: true,
            presetsSupported: _presetsSupported,
          );
        }
        return;
      }
      if (report.transitioning) {
        state = IkImpulseState(
          desired: state.desired,
          effective: state.effective,
          effectiveDelay: state.effectiveDelay,
          status: IkImpulseStatus.waiting,
          message: IkImpulseStrings.transitioning,
          transitioning: true,
          presetsSupported: _presetsSupported,
        );
        return;
      }
      if (!state.desired.enabled && !report.enabled) {
        state = IkImpulseState(
          desired: state.desired,
          presetsSupported: _presetsSupported,
        );
        return;
      }
      final active =
          state.desired.enabled &&
          report.enabled &&
          report.processedFrames > 0 &&
          report.presetId == state.desired.presetId;
      state = IkImpulseState(
        desired: state.desired,
        effective: ImpulseSettings(
          enabled: active,
          presetId: active ? report.presetId : state.desired.presetId,
        ),
        effectiveDelay: active
            ? Duration(microseconds: report.delayMicroseconds.clamp(0, 1 << 62))
            : Duration.zero,
        status: active ? IkImpulseStatus.active : IkImpulseStatus.waiting,
        message: active
            ? IkImpulseStrings.presetActive(_presetName(report.presetId))
            : IkImpulseStrings.waiting,
        processedFrames: active ? report.processedFrames : 0,
        presetsSupported: _presetsSupported,
      );
    } catch (error) {
      if (mounted && intent == _intent && request == _request) {
        if (_failure == null) {
          final operation = _pending.then((_) async {
            if (mounted && intent == _intent && request == _request) {
              await _fail(error, _backend, intent);
            }
          });
          _pending = operation.catchError((Object _) {});
          await operation;
        } else {
          _bypassPending = false;
          state = IkImpulseState(
            desired: state.desired,
            status: IkImpulseStatus.failed,
            message: IkImpulseStrings.bypassFailed(_failure!, error),
            presetsSupported: _presetsSupported,
          );
        }
      }
    } finally {
      _refreshing = false;
      _syncPolling();
    }
  }

  Future<void> _fail(
    Object error,
    ImpulseAudioCapable? backend,
    int intent,
  ) async {
    final failure = IkImpulseStrings.presetFailed(
      _presetName(state.desired.presetId),
      error,
    );
    _switchPending = false;
    var bypassPending = false;
    var message = failure;
    try {
      if (backend != null) {
        final disabled = _commanded.copyWith(enabled: false);
        await backend.applyImpulseAudio(disabled, ++_request);
        _commanded = disabled;
        _hasCommand = true;
        _backend = backend;
        bypassPending = true;
        message = IkImpulseStrings.bypassPending(failure);
      }
    } catch (bypassError) {
      message = IkImpulseStrings.bypassFailed(failure, bypassError);
    }
    if (!mounted || intent != _intent) return;
    _failure = failure;
    _bypassPending = bypassPending;
    state = IkImpulseState(
      desired: state.desired,
      status: IkImpulseStatus.failed,
      message: message,
      presetsSupported: _presetsSupported,
    );
  }

  String get _bypassComplete => state.desired.presetId == 0
      ? IkImpulseStrings.bypassComplete(_failure!)
      : IkImpulseStrings.presetBypassComplete(_failure!);

  bool get _needsPolling =>
      state.status == IkImpulseStatus.waiting ||
      state.status == IkImpulseStatus.active ||
      _bypassPending;

  void _syncPolling() {
    if (!mounted || !pollAutomatically) return;
    if (!_needsPolling) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    _timer ??= Timer.periodic(
      const Duration(milliseconds: 150),
      (_) => unawaited(refresh()),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
