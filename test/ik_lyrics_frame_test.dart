import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/features/player/presentation/providers/lyrics_offset_provider.dart';
import 'package:mconnect/features/player/presentation/providers/lyrics_provider.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/features/player/data/playback_keep_alive_service.dart';
import 'package:mconnect/features/player/data/playback_notification_service.dart';
import 'package:mconnect/lyrics/models/lyrics_line.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/ik/ik_lyrics_frame.dart';
import 'package:mconnect/video_app/ik/ik_playback_clock.dart';

import 'support/content_page_fakes.dart';

const _song = Song(
  id: 'frame',
  platform: PlatformType.qq,
  name: '相同文字',
  artists: [],
);
const _document = LyricsDocument(
  format: LyricsFormat.lrc,
  lines: [
    LyricsLine(timestamp: Duration.zero, text: '相同文字'),
    LyricsLine(timestamp: Duration(seconds: 10), text: '相同文字'),
    LyricsLine(timestamp: Duration(seconds: 20), text: '第三行'),
  ],
);

class _Clock implements IkPlaybackClockSource {
  final events = StreamController<IkPlaybackClockSnapshot>.broadcast(
    sync: true,
  );
  @override
  Duration elapsed = Duration.zero;
  @override
  IkPlaybackClockSnapshot snapshot = const IkPlaybackClockSnapshot(
    songKey: 'qq:frame',
    mediaGeneration: 1,
    position: Duration(milliseconds: 9500),
    status: IkPlaybackClockStatus.paused,
    paused: true,
  );
  @override
  Stream<IkPlaybackClockSnapshot> get snapshots => events.stream;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final status in [
    IkPlaybackClockStatus.waitingMedia,
    IkPlaybackClockStatus.unavailable,
  ]) {
    test('安卓冷启动暂停恢复以保存进度显示静态歌词 $status', () async {
      final clock = _Clock()
        ..snapshot = IkPlaybackClockSnapshot(status: status);
      final player = PlayerNotifier(
        audioController: IdleAudioController(),
        audioControllerFactory: IdleAudioController.new,
        keepAliveController: const NoopPlaybackKeepAliveController(),
        notificationController: const NoopPlaybackNotificationController(),
        stuckWatchdogInterval: Duration.zero,
        playbackHealthCheckInterval: Duration.zero,
        playbackMemorySaveInterval: Duration.zero,
      );
      player.state = const PlayerState(
        currentSong: _song,
        position: Duration(seconds: 22),
      );
      final offset = LyricsOffsetNotifier();
      final document = Completer<LyricsDocument>();
      final container = ProviderContainer(
        overrides: [
          playerProvider.overrideWith((ref) => player),
          lyricsProvider.overrideWith((ref) => document.future),
          lyricsOffsetProvider.overrideWith((ref) => offset),
          ikAndroidLyricClockProvider.overrideWithValue(clock),
        ],
      );
      final subscription = container.listen(ikLyricsFrameProvider, (_, _) {});
      addTearDown(() async {
        subscription.close();
        container.dispose();
        await clock.events.close();
      });
      expect(container.read(ikLyricsFrameProvider).ready, isFalse);
      document.complete(_document);
      await container.read(lyricsProvider.future);
      await Future<void>.delayed(Duration.zero);
      var frame = container.read(ikLyricsFrameProvider);
      expect(frame.ready, isTrue);
      expect(frame.position, const Duration(seconds: 22));
      expect(frame.usesPlayerPosition, isTrue);
      expect(frame.payload(playing: false, hasSong: true).text, '第三行');
      expect(frame.motionEnabled, isFalse);
      expect(frame.payload(playing: false, hasSong: true).highlightRate, 0);

      await offset.setOffset(const Duration(seconds: -5));
      frame = container.read(ikLyricsFrameProvider);
      expect(frame.position, const Duration(seconds: 17));
      expect(frame.index, 1);

      player.state = player.state.copyWith(isTransitioning: true);
      expect(container.read(ikLyricsFrameProvider).ready, isFalse);
      player.state = player.state.copyWith(
        isTransitioning: false,
        isPlaying: true,
      );
      expect(container.read(ikLyricsFrameProvider).ready, isFalse);
      player.state = player.state.copyWith(
        isPlaying: false,
        error: () => '播放失败',
      );
      expect(container.read(ikLyricsFrameProvider).ready, isFalse);
      player.state = player.state.copyWith(error: () => null);
      expect(container.read(ikLyricsFrameProvider).ready, isTrue);

      clock.snapshot = IkPlaybackClockSnapshot(
        status: status,
        pendingSeek: true,
      );
      clock.events.add(clock.snapshot);
      expect(container.read(ikLyricsFrameProvider).ready, isFalse);

      clock.snapshot = const IkPlaybackClockSnapshot(
        songKey: 'qq:other',
        status: IkPlaybackClockStatus.paused,
        position: Duration(seconds: 25),
        paused: true,
      );
      clock.events.add(clock.snapshot);
      expect(container.read(ikLyricsFrameProvider).ready, isFalse);
      clock.snapshot = const IkPlaybackClockSnapshot(
        songKey: 'qq:frame',
        status: IkPlaybackClockStatus.paused,
        position: Duration(seconds: 12),
        paused: true,
      );
      clock.events.add(clock.snapshot);
      expect(
        container.read(ikLyricsFrameProvider).position,
        const Duration(seconds: 7),
      );
      expect(container.read(ikLyricsFrameProvider).usesPlayerPosition, isFalse);
    });
  }

  test('T04 偏移只加一次且三处共享选行结果', () async {
    final clock = _Clock();
    final player = PlayerNotifier(
      audioController: IdleAudioController(),
      audioControllerFactory: IdleAudioController.new,
      keepAliveController: const NoopPlaybackKeepAliveController(),
      notificationController: const NoopPlaybackNotificationController(),
      stuckWatchdogInterval: Duration.zero,
      playbackHealthCheckInterval: Duration.zero,
      playbackMemorySaveInterval: Duration.zero,
    );
    player.state = const PlayerState(
      currentSong: _song,
      position: Duration(seconds: 9),
    );
    final offset = LyricsOffsetNotifier();
    final container = ProviderContainer(
      overrides: [
        playerProvider.overrideWith((ref) => player),
        lyricsProvider.overrideWith((ref) async => _document),
        lyricsOffsetProvider.overrideWith((ref) => offset),
        ikPlaybackClockProvider.overrideWithValue(clock),
      ],
    );
    final subscription = container.listen(ikLyricsFrameProvider, (_, _) {});
    await container.read(lyricsProvider.future);
    await Future<void>.delayed(Duration.zero);
    final records = <(int, int, int)>[];
    for (final milliseconds in [0, 500, -500, 5000, -5000]) {
      await offset.setOffset(Duration(milliseconds: milliseconds));
      final frame = container.read(ikLyricsFrameProvider);
      records.add((milliseconds, frame.position.inMilliseconds, frame.index));
      expect(
        frame.payload(playing: false, hasSong: true).text,
        _document.lines[frame.index].text,
      );
    }
    expect(records, [
      (0, 9500, 0),
      (500, 10000, 1),
      (-500, 9000, 0),
      (5000, 14500, 1),
      (-5000, 4500, 0),
    ]);
    final firstKey = container.read(ikLyricsFrameProvider).lineKey;
    await offset.setOffset(const Duration(milliseconds: 500));
    expect(container.read(ikLyricsFrameProvider).lineKey, isNot(firstKey));
    clock.snapshot = const IkPlaybackClockSnapshot(
      songKey: 'qq:other',
      status: IkPlaybackClockStatus.sampled,
      position: Duration(seconds: 20),
    );
    clock.events.add(clock.snapshot);
    expect(container.read(ikLyricsFrameProvider).ready, isFalse);
    expect(container.read(ikLyricsFrameProvider).index, -1);
    clock.snapshot = const IkPlaybackClockSnapshot();
    clock.events.add(clock.snapshot);
    expect(container.read(ikLyricsFrameProvider).ready, isFalse);
    expect(container.read(ikLyricsFrameProvider).usesPlayerPosition, isFalse);
    subscription.close();
    container.dispose();
    await clock.events.close();
  });

  for (final speed in [1.0, 1.5, 2.0]) {
    test('T02 扫色速率以毫秒为单位 $speed倍', () {
      final frame = IkLyricsFrame(
        position: const Duration(seconds: 5),
        offset: Duration.zero,
        index: 0,
        lineKey: 'first',
        document: _document,
        motionEnabled: true,
        speed: speed,
        ready: true,
      );
      final payload = frame.payload(playing: true, hasSong: true);
      expect(payload.highlightProgress, .5);
      expect(payload.highlightRate, closeTo(speed / 10000, .00000001));
    });
  }
}
