import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/audio_effects/presentation/providers/audio_effects_provider.dart';
import '../../features/player/data/playback_notification_service.dart';
import '../../features/player/presentation/providers/player_provider.dart';
import '../../l10n/ik_runtime_strings.dart';
import '../ios/ios_effects_bridge.dart';
import 'mobile/ik_mobile_preview.dart';

enum IkAudioStatus { idle, applying, applied, unsupported, failed }

class IkAudioState {
  const IkAudioState(this.status) : waitingForPlayback = false;
  const IkAudioState.waiting()
    : status = IkAudioStatus.idle,
      waitingForPlayback = true;
  final IkAudioStatus status;
  final bool waitingForPlayback;

  String get message => waitingForPlayback
      ? IkRuntimeStrings.audioWaiting
      : switch (status) {
          IkAudioStatus.idle ||
          IkAudioStatus.applying => IkRuntimeStrings.audioApplying,
          IkAudioStatus.applied => IkRuntimeStrings.audioApplied,
          IkAudioStatus.unsupported => IkRuntimeStrings.audioUnsupported,
          IkAudioStatus.failed => IkRuntimeStrings.audioApplyFailed,
        };
}

final ikAudioRuntimeProvider =
    StateNotifierProvider<IkAudioCoordinator, IkAudioState>((ref) {
      final player = ref.read(playerProvider.notifier);
      final coordinator = IkAudioCoordinator(
        setFade: (enabled, duration) =>
            player.setFadeOptions(enabled: enabled, duration: duration),
        applyEqualizer: player.applyEqualizerSettingsVerified,
      );
      Future<void>? iosCapabilityReady;
      if (ikIosEffectsEnabled) {
        final capability = player.spatialAudioCapability;
        if (capability is IosEqualizerPlaybackGate) {
          iosCapabilityReady = (capability as IosEqualizerPlaybackGate)
              .supportsIosEqualizer()
              .then((ready) {
                if (!coordinator.mounted || !ready) return;
                coordinator.waitForPlaybackWhen(
                  () => !ref.read(playerProvider).isPlaying,
                );
              });
          ref.listen(playerProvider.select((state) => state.isPlaying), (
            _,
            playing,
          ) {
            if (playing) unawaited(coordinator.applyWaitingEqualizer());
          });
        }
      }
      if (ikAndroidPagePreviewEnabled) {
        final audio = AudioServicePlayerController.instance;
        coordinator.waitForPlaybackWhen(
          () =>
              (audio.activeAndroidAudioSessionId ?? 0) <= 0 &&
              !ref.read(playerProvider).isPlaying,
        );
        final sessions = audio.activeAndroidAudioSessionIds.listen(
          (id) {
            if ((id ?? 0) > 0) unawaited(coordinator.applyWaitingEqualizer());
          },
          onError: (Object _) {
            // 播放错误由播放器报告。下一次开始播放仍可唤起待用曲线。
          },
        );
        ref.onDispose(sessions.cancel);
        ref.listen(playerProvider.select((state) => state.isPlaying), (
          _,
          playing,
        ) {
          if (playing) unawaited(coordinator.applyWaitingEqualizer());
        });
      }
      ref.listen(
        audioEffectsSettingsProvider,
        (_, next) => unawaited(coordinator.apply(next)),
      );
      // 延迟首次发布，避免 provider 在 widget 建树过程中更新自身依赖。
      final initial = ref.read(audioEffectsSettingsProvider);
      unawaited(
        Future<void>.microtask(() async {
          try {
            await iosCapabilityReady;
          } catch (_) {
            // 接线失败由正式 apply 入口呈现，不能永久停在等待播放。
          }
          await coordinator.apply(initial);
        }),
      );
      return coordinator;
    });

class IkAudioCoordinator extends StateNotifier<IkAudioState> {
  IkAudioCoordinator({required this.setFade, required this.applyEqualizer})
    : super(const IkAudioState(IkAudioStatus.idle));

  final void Function(bool, Duration) setFade;
  final Future<void> Function(AudioEffectsSettings) applyEqualizer;
  AudioEffectsSettings? _last;
  bool Function()? _shouldWaitForPlayback;
  int _generation = 0;

  void waitForPlaybackWhen(bool Function() shouldWait) =>
      _shouldWaitForPlayback = shouldWait;

  Future<void> applyWaitingEqualizer() async {
    if (mounted && state.waitingForPlayback) await apply(_last!, force: true);
  }

  Future<void> apply(AudioEffectsSettings next, {bool force = false}) async {
    if (!mounted) return;
    final previous = _last;
    _last = next;
    if (previous?.fadeEnabled != next.fadeEnabled ||
        previous?.fadeDuration != next.fadeDuration) {
      setFade(next.fadeEnabled, next.fadeDuration);
    }
    if (!force &&
        previous?.equalizerEnabled == next.equalizerEnabled &&
        listEquals(
          previous?.effectiveEqualizerBandGains,
          next.effectiveEqualizerBandGains,
        )) {
      return;
    }
    final generation = ++_generation;
    // 平直及关闭走后端的旁路，只有需要实际增益的曲线依赖会话参数。
    if (_shouldWaitForPlayback?.call() == true &&
        next.equalizerEnabled &&
        next.effectiveEqualizerBandGains.any((gain) => gain.abs() >= 0.01)) {
      state = const IkAudioState.waiting();
      return;
    }
    state = const IkAudioState(IkAudioStatus.applying);
    try {
      await applyEqualizer(next);
      if (mounted && generation == _generation) {
        state = const IkAudioState(IkAudioStatus.applied);
      }
    } on UnsupportedError {
      if (mounted && generation == _generation) {
        state = const IkAudioState(IkAudioStatus.unsupported);
      }
    } catch (_) {
      if (mounted && generation == _generation) {
        state = const IkAudioState(IkAudioStatus.failed);
      }
    }
  }

  Future<void> retry() =>
      apply(_last ?? const AudioEffectsSettings(), force: true);
}
