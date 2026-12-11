import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/floating_lyrics/data/floating_lyrics_models.dart';
import '../../features/player/presentation/providers/lyrics_offset_provider.dart';
import '../../features/player/presentation/providers/lyrics_provider.dart';
import '../../features/player/presentation/providers/player_provider.dart';
import '../../lyrics/lyrics_progress.dart';
import '../../lyrics/models/lyrics_line.dart';
import '../../l10n/video_strings.dart';
import 'ik_impulse_runtime.dart';
import 'ik_playback_clock.dart';

class IkLyricsFrame {
  const IkLyricsFrame({
    required this.position,
    required this.offset,
    required this.index,
    required this.lineKey,
    required this.document,
    required this.motionEnabled,
    required this.speed,
    required this.ready,
    this.sessionKey,
    this.pendingSeek = false,
    this.usesPlayerPosition = false,
  });

  final Duration position, offset;
  final int index;
  final String lineKey;
  final LyricsDocument? document;
  final bool motionEnabled, ready;
  final double? speed;
  final Object? sessionKey;
  final bool pendingSeek;
  final bool usesPlayerPosition;

  FloatingLyricsPayload payload({
    required bool playing,
    required bool hasSong,
  }) {
    final lines = document?.lines;
    if (!ready || lines == null || index < 0 || index >= lines.length) {
      return FloatingLyricsPayload(
        text: VideoStrings.noLyrics,
        lineKey: lineKey,
        sessionKey: sessionKey?.toString(),
        motionEnabled: false,
        isPlaying: playing,
        hasSong: hasSong,
      );
    }
    final line = lines[index];
    final next = index + 1 < lines.length ? lines[index + 1] : null;
    final progress = playedFraction(
      line,
      position,
      nextTimestamp: next?.timestamp,
    );
    final nextProgress = playedFraction(
      line,
      position + Duration(microseconds: (50000 * (speed ?? 0)).round()),
      nextTimestamp: next?.timestamp,
    );
    return FloatingLyricsPayload(
      text: line.text,
      lineKey: lineKey,
      sessionKey: sessionKey?.toString(),
      motionEnabled: motionEnabled,
      translation: line.translation,
      nextText: next?.text ?? '',
      highlightProgress: progress,
      highlightRate: motionEnabled
          ? ((nextProgress - progress) / 50).clamp(0, .01)
          : 0,
      isPlaying: playing,
      hasSong: hasSong,
    );
  }
}

class IkPlaybackClockDisplay
    extends
        StateNotifier<({IkPlaybackClockSnapshot snapshot, Duration elapsed})> {
  IkPlaybackClockDisplay(this.source)
    : super((snapshot: source.snapshot, elapsed: source.elapsed)) {
    _subscription = source.snapshots.listen((snapshot) {
      state = (snapshot: snapshot, elapsed: source.elapsed);
      _schedule();
    });
    _schedule();
  }

  final IkPlaybackClockSource source;
  ({IkPlaybackClockSnapshot snapshot, Duration elapsed}) get sample => state;
  late final StreamSubscription<IkPlaybackClockSnapshot> _subscription;
  Timer? _timer;

  void _schedule() {
    _timer?.cancel();
    _timer = null;
    if (!state.snapshot.motionEnabledAt(source.elapsed)) return;
    _timer = Timer(const Duration(milliseconds: 50), () {
      if (!mounted) return;
      state = (snapshot: source.snapshot, elapsed: source.elapsed);
      _schedule();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    unawaited(_subscription.cancel());
    super.dispose();
  }
}

final _clockDisplayProvider = StateNotifierProvider.autoDispose
    .family<
      IkPlaybackClockDisplay,
      ({IkPlaybackClockSnapshot snapshot, Duration elapsed}),
      IkPlaybackClockSource
    >((ref, source) => IkPlaybackClockDisplay(source));

final ikLyricsFrameProvider = Provider.autoDispose<IkLyricsFrame>((ref) {
  final desktopClock = ref.watch(ikPlaybackClockProvider);
  final source = desktopClock ?? ref.watch(ikMobilePlaybackClockProvider);
  final song = ref.watch(playerProvider.select((state) => state.currentSong));
  final transitioning = ref.watch(
    playerProvider.select((state) => state.isTransitioning),
  );
  final lyrics = ref.watch(lyricsProvider);
  final manualOffset = ref.watch(lyricsOffsetProvider);
  final impulseDelay = ikClearImpulsePreviewEnabled
      ? ref.watch(
          ikImpulseRuntimeProvider.select((state) => state.effectiveDelay),
        )
      : Duration.zero;
  final offset = manualOffset - impulseDelay;
  final songKey = song == null ? null : lyricsOffsetSongKey(song);
  final display = source == null
      ? null
      : ref.watch(_clockDisplayProvider(source));
  final snapshot = display?.snapshot;
  // 安卓恢复播放记忆时，音频在续播后才加载，暂停歌词使用已保存的进度。
  final restoredPaused =
      desktopClock == null &&
      source != null &&
      snapshot != null &&
      snapshot.songKey == null &&
      !snapshot.pendingSeek &&
      (snapshot.status == IkPlaybackClockStatus.waitingMedia ||
          snapshot.status == IkPlaybackClockStatus.unavailable) &&
      !ref.watch(playerProvider.select((state) => state.isPlaying)) &&
      ref.watch(playerProvider.select((state) => state.error)) == null;
  final mediaReady =
      snapshot == null ||
      restoredPaused ||
      (snapshot.songKey == songKey &&
          snapshot.status != IkPlaybackClockStatus.waitingMedia &&
          snapshot.status != IkPlaybackClockStatus.unavailable);
  final document = lyrics.isLoading || lyrics.hasError
      ? null
      : lyrics.valueOrNull;
  final ready =
      song != null &&
      !transitioning &&
      mediaReady &&
      document != null &&
      document.lines.isNotEmpty;
  final audioPosition =
      display == null ||
          (snapshot!.songKey != songKey ||
              snapshot.status == IkPlaybackClockStatus.waitingMedia ||
              snapshot.status == IkPlaybackClockStatus.unavailable)
      ? ref.watch(playerProvider.select((state) => state.position))
      : display.snapshot.positionAt(display.elapsed);
  final position = applyLyricsOffset(audioPosition, offset);
  final index = !ready || document.lines.isEmpty
      ? -1
      : document.format == LyricsFormat.unknown
      ? 0
      : document.lines.lastIndexWhere((line) => line.timestamp <= position);
  return IkLyricsFrame(
    position: position,
    offset: offset,
    index: index,
    lineKey:
        '$songKey/${snapshot?.mediaGeneration ?? 0}/${snapshot?.seekGeneration ?? 0}/${identityHashCode(document)}/$index/${index >= 0 ? document!.lines[index].timestamp.inMicroseconds : -1}',
    document: document,
    motionEnabled:
        ready &&
        display != null &&
        display.snapshot.motionEnabledAt(display.elapsed),
    speed: snapshot?.speed,
    ready: ready,
    sessionKey: (songKey, snapshot?.mediaGeneration, snapshot?.seekGeneration),
    pendingSeek: snapshot?.pendingSeek ?? false,
    usesPlayerPosition: restoredPaused,
  );
});
