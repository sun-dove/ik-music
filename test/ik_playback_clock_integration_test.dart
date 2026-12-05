import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/features/player/data/ik_playback_clock_backend.dart';
import 'package:mconnect/features/player/data/playback_keep_alive_service.dart';
import 'package:mconnect/features/player/data/playback_notification_service.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/ik/ik_playback_clock.dart';
import 'package:mconnect/video_app/multi_source/multi_source_player.dart';
import 'package:mconnect/video_app/multi_source/source_collection.dart';
import 'package:mconnect/video_app/multi_source/source_coordinator.dart';
import 'package:mconnect/video_app/video_preferences.dart';

import 'support/content_page_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (platform, enabled) in [
    (AppPlatform.windows, false),
    (AppPlatform.windows, true),
    (AppPlatform.android, true),
  ]) {
    test('LYRIC CLOCK T01 $platform 多源入口clock=$enabled保留节流与传输', () async {
      PlatformUtils.setDebugOverride(platform);
      addTearDown(() => PlatformUtils.setDebugOverride(null));
      final audio = _Audio();
      final router = PreparedSourceRouter(
        platformResolver: (_) => FakeContentPlatform(type: PlatformType.qq),
        fixedQuality: (_) => AudioLevel.low,
      );
      if (enabled) {
        if (platform == AppPlatform.android) {
          router.enableAndroidLyricClock();
        } else {
          router.enableWindowsPlaybackClock();
        }
      }
      final player = _player(audio, router);
      final clock = router.playbackClock as IkPlaybackClockController?;
      final subscription = clock?.snapshots.listen((_) {});
      addTearDown(() async {
        player.dispose();
        await subscription?.cancel();
        await clock?.dispose();
        await audio.dispose();
      });
      player.setFadeOptions(enabled: false, duration: Duration.zero);
      await player.playSong(_song);
      await pumpEventQueue();
      expect(player.state.error, isNull);
      expect(audio.calls, ['stop', 'load', 'play']);
      final legacy = <int>[];
      final precise = <int>[];
      for (final milliseconds in [10000, 10100, 10350, 10900, 11000]) {
        audio.emit(Duration(milliseconds: milliseconds));
        await pumpEventQueue();
        await clock?.sampleNow();
        legacy.add(player.state.position.inMilliseconds);
        if (clock != null) {
          precise.add(clock.snapshot.position.inMilliseconds);
        }
      }
      expect(legacy, [10000, 10000, 10000, 10000, 11000]);
      if (enabled) {
        expect(precise, [10000, 10100, 10350, 10900, 11000]);
        expect(clock!.snapshot.songKey, 'qq:clock-integration');
        expect(audio.reads, greaterThan(0));
      } else {
        expect(router.playbackClock, isNull);
        expect(audio.reads, 0);
      }
    });
  }

  test('LYRIC CLOCK T03 真实seek乐观旧状态不污染精细已确认位置', () async {
    PlatformUtils.setDebugOverride(AppPlatform.windows);
    addTearDown(() => PlatformUtils.setDebugOverride(null));
    final audio = _Audio();
    final router = PreparedSourceRouter(
      platformResolver: (_) => FakeContentPlatform(type: PlatformType.qq),
      fixedQuality: (_) => AudioLevel.low,
    )..enableWindowsPlaybackClock();
    final player = _player(audio, router);
    final clock = router.playbackClock! as IkPlaybackClockController;
    final subscription = clock.snapshots.listen((_) {});
    addTearDown(() async {
      player.dispose();
      await subscription.cancel();
      await clock.dispose();
      await audio.dispose();
    });
    player.setFadeOptions(enabled: false, duration: Duration.zero);
    await player.playSong(_song);
    await pumpEventQueue();
    audio.emit(const Duration(seconds: 10));
    await clock.sampleNow();
    final operation = Completer<void>();
    audio.seekOperation = operation;
    final seeking = player.seek(const Duration(seconds: 20));
    await pumpEventQueue();
    expect(player.state.position, const Duration(seconds: 20));
    final held = clock.snapshot.position;
    expect(held.inMicroseconds, inInclusiveRange(10000000, 10250000));
    expect(clock.snapshot.pendingSeek, isTrue);
    operation.complete();
    await seeking;
    await pumpEventQueue();
    expect(clock.snapshot.position, held);
    expect(clock.snapshot.pendingSeek, isTrue);
    audio.actualPosition = const Duration(seconds: 20);
    await clock.sampleNow();
    expect(clock.snapshot.position, const Duration(seconds: 20));
    expect(clock.snapshot.pendingSeek, isFalse);
    expect(clock.snapshot.seekGeneration, 1);
    router.cancelMedia();
    audio.emit(const Duration(seconds: 25));
    await clock.sampleNow();
    expect(clock.snapshot.songKey, isNull);
    expect(clock.snapshot.position, Duration.zero);
  });

  test('LYRIC CLOCK T04 Android显式请求也不能启动Windows精细能力', () {
    PlatformUtils.setDebugOverride(AppPlatform.android);
    addTearDown(() => PlatformUtils.setDebugOverride(null));
    final router = PreparedSourceRouter(
      platformResolver: (_) => FakeContentPlatform(type: PlatformType.qq),
      fixedQuality: (_) => AudioLevel.low,
    )..enableWindowsPlaybackClock();
    expect(router.playbackClock, isNull);
  });
}

const _song = Song(
  id: 'clock-integration',
  platform: PlatformType.qq,
  name: '精细时钟正式契约',
  artists: [],
  duration: Duration(seconds: 30),
);

MultiSourceVideoPlayerNotifier _player(
  _Audio audio,
  PreparedSourceRouter router,
) => MultiSourceVideoPlayerNotifier(
  settings: SourceSettings(VideoPreferences(_Box())),
  router: router,
  resolve: (_, _, _) => throw const SourceFailure('unused', 'unused'),
  audioController: audio,
  audioControllerFactory: _Audio.new,
  keepAliveController: const NoopPlaybackKeepAliveController(),
  notificationController: const NoopPlaybackNotificationController(),
);

class _Box extends Fake implements Box {
  @override
  dynamic get(dynamic key, {dynamic defaultValue}) => defaultValue;
}

class _Audio extends IdleAudioController implements IkPlaybackClockBackend {
  final calls = <String>[];
  final _positions = StreamController<Duration>.broadcast(sync: true);
  Duration actualPosition = Duration.zero;
  Duration _position = Duration.zero;
  bool _playing = false;
  int entry = 0;
  int reads = 0;
  Completer<void>? seekOperation;
  Future<void>? _closing;

  @override
  bool get playing => _playing;

  @override
  Duration get position => _position;

  @override
  Stream<Duration> get positionStream => _positions.stream;

  void emit(Duration value) {
    actualPosition = value;
    _position = value;
    _positions.add(value);
  }

  @override
  Future<void> setUrl(String url) async {
    calls.add('load');
    entry++;
  }

  @override
  Future<void> play() async {
    calls.add('play');
    _playing = true;
  }

  @override
  Future<void> stop() async {
    calls.add('stop');
    _playing = false;
  }

  @override
  Future<void> pause() async {
    calls.add('pause');
    _playing = false;
  }

  @override
  Future<void> seek(Duration position) async {
    calls.add('seek');
    await seekOperation?.future;
    _position = position;
    _positions.add(position);
  }

  @override
  Future<IkPlaybackClockIdentity?> readPlaybackClockIdentity(
    String expectedUrl,
  ) async => IkPlaybackClockIdentity(owner: this, entryId: '$entry');

  @override
  Future<IkPlaybackClockReading?> readPlaybackClock(
    IkPlaybackClockIdentity identity,
  ) async {
    reads++;
    return IkPlaybackClockReading(
      identity: IkPlaybackClockIdentity(owner: this, entryId: '$entry'),
      position: actualPosition,
      duration: const Duration(seconds: 30),
      speed: 1,
      paused: !_playing,
      buffering: false,
      seeking: false,
      completed: false,
      idle: false,
      coreIdle: false,
    );
  }

  @override
  Future<void> dispose() => _closing ??= _positions.close();
}
