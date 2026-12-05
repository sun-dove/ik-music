import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/features/player/data/media_kit_windows_audio_controller.dart';
import 'package:mconnect/features/player/data/playback_keep_alive_service.dart';
import 'package:mconnect/features/player/data/playback_notification_service.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/platform/qq/qq_platform.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';
import 'package:mconnect/video_app/multi_source/balanced_source_planner.dart';
import 'package:mconnect/video_app/multi_source/multi_source_player.dart';
import 'package:mconnect/video_app/multi_source/source_collection.dart';
import 'package:mconnect/video_app/multi_source/source_coordinator.dart';
import 'package:mconnect/video_app/video_preferences.dart';

const _song = Song(
  id: 'public-unheard-budget',
  name: '公开人工起播预算',
  platform: PlatformType.qq,
  artists: [],
  duration: Duration(minutes: 3),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => PlatformUtils.setDebugOverride(AppPlatform.windows));
  tearDown(() => PlatformUtils.setDebugOverride(null));

  test('RU01 Windows真实五秒确认无进度超时不得自动续25秒', () async {
    final fixture = _Fixture(expectedRebuilds: 1);
    addTearDown(fixture.close);
    await fixture.start();
    final deadline = fixture.deadline;
    final mediaToken = fixture.player.router.mediaToken;
    expect(fixture.player.state.isPlaying, isTrue);
    expect(fixture.player.state.position, Duration.zero);
    await fixture.waitForRequests(2, timeout: const Duration(seconds: 7));
    expect(fixture.backend.positionsSent, isEmpty);
    expect(fixture.backend.plays, hasLength(1));
    expect(mediaToken.isCancelled, isTrue);
    _expectSameDeadline(fixture.deadline, deadline);
    expect(
      fixture.player.router.timeLeft!(),
      lessThan(const Duration(seconds: 21)),
    );
    expect(fixture.view.details, contains('超时'));
    expect(
      fixture.requests.map((request) => request.candidate.key).toSet(),
      hasLength(2),
    );
  });

  test('RU02 新入口尚无自然进度的异步play错误不得续预算', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    await fixture.start();
    final deadline = fixture.deadline;
    await Future<void>.delayed(const Duration(milliseconds: 180));
    fixture.backend.failPlay(0);
    await fixture.waitForRequests(2);
    expect(fixture.backend.positionsSent, isEmpty);
    _expectSameDeadline(fixture.deadline, deadline);
  });

  test('RU03 原默认入口无自然进度错误仍保持原续预算契约', () async {
    final fixture = _Fixture(enable: false);
    addTearDown(fixture.close);
    await fixture.start();
    final deadline = fixture.deadline;
    await Future<void>.delayed(const Duration(milliseconds: 180));
    fixture.backend.failPlay(0);
    await fixture.waitForRequests(2);
    expect(fixture.backend.positionsSent, isEmpty);
    _expectRenewedDeadline(fixture.deadline, deadline);
    expect(
      fixture.player.router.timeLeft!(),
      greaterThan(const Duration(seconds: 14)),
    );
    expect(
      fixture.player.router.timeLeft!(),
      lessThanOrEqualTo(const Duration(seconds: 15)),
    );
  });

  test('RU04 当前候选真实自然进度后媒体错误保留有限新轮', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    await fixture.start();
    final deadline = fixture.deadline;
    await fixture.naturalProgress();
    await Future<void>.delayed(const Duration(milliseconds: 180));
    fixture.backend.failMedia();
    await fixture.waitForRequests(2);
    _expectRenewedDeadline(fixture.deadline, deadline);
    expect(
      fixture.player.router.timeLeft!(),
      greaterThan(const Duration(seconds: 24)),
    );
    expect(
      fixture.player.router.timeLeft!(),
      lessThanOrEqualTo(const Duration(seconds: 25)),
    );
  });

  test('RU05 A已听续轮后B尚未听到的错误不能沿用A证据再次续轮', () async {
    final fixture = _Fixture(holdResolutionAfter: 2);
    addTearDown(fixture.close);
    await fixture.start();
    final firstDeadline = fixture.deadline;
    await fixture.naturalProgress();
    await Future<void>.delayed(const Duration(milliseconds: 180));
    fixture.backend.failMedia();
    await fixture.waitForRequests(2);
    await fixture.waitForPlays(2);
    await fixture.settle();
    final renewedDeadline = fixture.deadline;
    _expectRenewedDeadline(renewedDeadline, firstDeadline);
    expect(fixture.view.sourceName, fixture.requests[1].candidate.name);
    expect(fixture.player.state.position, const Duration(seconds: 2));
    final positionsBeforeFailure = [...fixture.backend.positionsSent];
    await Future<void>.delayed(const Duration(milliseconds: 180));
    fixture.backend.failPlay(1);
    await fixture.waitForRequests(3);
    expect(fixture.backend.positionsSent, positionsBeforeFailure);
    _expectSameDeadline(fixture.deadline, renewedDeadline);
    expect(
      fixture.requests.map((request) => request.candidate.key).toSet(),
      hasLength(3),
    );
  });

  test('RU06 首次自然进度前seek与重复位置不构成已听证据', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    await fixture.start();
    final deadline = fixture.deadline;
    await fixture.player.seek(const Duration(seconds: 42));
    fixture.backend.tick(const Duration(seconds: 42));
    await fixture.settle();
    expect(fixture.player.state.position, const Duration(seconds: 42));
    await Future<void>.delayed(const Duration(milliseconds: 180));
    fixture.backend.failPlay(0);
    await fixture.waitForRequests(2);
    _expectSameDeadline(fixture.deadline, deadline);
  });

  test('RU07 首次自然进度前暂停后的迟到位置不构成已听证据', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    await fixture.start();
    final deadline = fixture.deadline;
    await fixture.player.pause();
    fixture.backend.tick(const Duration(seconds: 1));
    fixture.backend.tick(const Duration(seconds: 2));
    await fixture.settle();
    expect(fixture.player.state.isPlaying, isFalse);
    expect(fixture.requests, hasLength(1));
    await fixture.player.togglePlay();
    await fixture.waitForPlays(2);
    await fixture.settle();
    await Future<void>.delayed(const Duration(milliseconds: 180));
    fixture.backend.failPlay(1);
    await fixture.waitForRequests(2);
    _expectSameDeadline(fixture.deadline, deadline);
  });

  test('RU08 已自然播放的同候选暂停拖动后恢复仍保留已听资格', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    await fixture.start();
    final deadline = fixture.deadline;
    await fixture.naturalProgress();
    await fixture.player.pause();
    await fixture.player.seek(const Duration(seconds: 42));
    await fixture.player.togglePlay();
    await fixture.waitForPlays(2);
    await fixture.settle();
    await Future<void>.delayed(const Duration(milliseconds: 180));
    fixture.backend.failPlay(1);
    await fixture.waitForRequests(2);
    _expectRenewedDeadline(fixture.deadline, deadline);
  });
}

void _expectSameDeadline(DateTime actual, DateTime expected) {
  expect(
    actual.difference(expected).inMilliseconds.abs(),
    lessThan(60),
    reason: '未自然播放的当前候选只能使用本轮原deadline，不得自动重开预算',
  );
}

void _expectRenewedDeadline(DateTime actual, DateTime previous) {
  expect(
    actual.difference(previous),
    greaterThan(const Duration(milliseconds: 100)),
    reason: '原默认入口或已自然播放的当前候选仍须保持既有有限续轮',
  );
}

class _Fixture {
  _Fixture({
    bool enable = true,
    this.holdResolutionAfter = 1,
    this.expectedRebuilds = 0,
  }) {
    settings = SourceSettings(VideoPreferences(_MemoryBox()))
      ..value = SourceCollection(
        autoSwitch: true,
        sourceFirst: true,
        entries: [
          for (final name in ['A', 'B', 'C', 'D'])
            SourceEntry(
              name,
              LxSourceConfig(
                name: '公开$name',
                version: '1',
                origin: Uri.https('fixture.example', '/$name.js'),
                script: 'public-fixture',
                sha256: name,
                enabled: true,
                sources: const {
                  'tx': ['128k'],
                },
              ),
            ),
        ],
      );
    final controller = MediaKitWindowsAudioController(
      backendFactory: () => backend,
    );
    player = MultiSourceVideoPlayerNotifier(
      settings: settings,
      router: PreparedSourceRouter(
        platformResolver: (_) => QqPlatform(),
        fixedQuality: (_) => AudioLevel.low,
      )..enableWindowsProgressConfirmedPlay(),
      balancedPlanner: BalancedSourcePlanner(rotateColdSources: true),
      smartBalancedEnabled: () => true,
      quickSourceRecovery: true,
      preservePlaybackOnSettingsChange: true,
      quickResolveTimeout: const Duration(seconds: 5),
      quickLoadTimeout: const Duration(seconds: 5),
      quickBudget: const Duration(seconds: 15),
      resolve: (_, candidate, token) {
        final request = _Request(candidate, token);
        requests.add(request);
        if (requests.length <= holdResolutionAfter) request.succeed();
        return request.completion.future;
      },
      onProgress: (value) => view = value,
      audioController: controller,
      audioControllerFactory: () {
        rebuilds++;
        return MediaKitWindowsAudioController(
          backendFactory: () {
            final replacement = _Backend();
            replacements.add(replacement);
            return replacement;
          },
        );
      },
      notificationController: const NoopPlaybackNotificationController(),
      keepAliveController: const NoopPlaybackKeepAliveController(),
    );
    if (enable) player.enableResilientBalancedRecovery();
  }

  final int holdResolutionAfter;
  final int expectedRebuilds;
  final backend = _Backend();
  final replacements = <_Backend>[];
  final requests = <_Request>[];
  late final SourceSettings settings;
  late final MultiSourceVideoPlayerNotifier player;
  SourcePlaybackView view = const SourcePlaybackView();
  var rebuilds = 0;
  var _closed = false;

  DateTime get deadline => DateTime.now().add(player.router.timeLeft!());

  Future<void> start() async {
    await player.playSong(_song).timeout(const Duration(seconds: 3));
    await settle();
    expect(requests, hasLength(1));
    expect(backend.plays, hasLength(1));
    expect(player.state.error, isNull);
    expect(view.sourceName, requests.first.candidate.name);
    expect(player.state.position, Duration.zero);
  }

  Future<void> settle() async {
    for (var turn = 0; turn < 5; turn++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  Future<void> naturalProgress() async {
    backend.tick(const Duration(seconds: 1));
    await settle();
    backend.tick(const Duration(seconds: 2));
    await settle();
    expect(player.state.position, const Duration(seconds: 2));
    expect(player.state.isPlaying, isTrue);
    expect(player.state.error, isNull);
  }

  Future<void> waitForRequests(
    int count, {
    Duration timeout = const Duration(seconds: 3),
  }) => _waitFor(() => requests.length >= count, timeout);

  Future<void> waitForPlays(int count) =>
      _waitFor(() => backend.plays.length >= count, const Duration(seconds: 3));

  Future<void> _waitFor(bool Function() ready, Duration timeout) async {
    final watch = Stopwatch()..start();
    while (!ready() && watch.elapsed < timeout) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(ready(), isTrue, reason: '公开人工事件未在有界等待内发生');
    await settle();
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await player.pause().timeout(const Duration(seconds: 3));
    for (final request in requests) {
      request.succeed();
    }
    for (final audio in [backend, ...replacements]) {
      for (final play in audio.plays) {
        if (!play.isCompleted) play.complete();
      }
    }
    await settle();
    player.dispose();
    settings.dispose();
    await Future.wait(
      [backend, ...replacements].map((audio) => audio.closed.future),
    ).timeout(const Duration(seconds: 3));
    expect(rebuilds, expectedRebuilds, reason: '保持TimeoutException既有重建次数');
  }
}

class _Request {
  _Request(this.candidate, this.token);
  final SourceCandidate candidate;
  final CancelToken token;
  final completion = Completer<ResolvedSource>();

  void succeed() {
    if (completion.isCompleted) return;
    completion.complete(
      ResolvedSource(
        candidate,
        Uri.https('fixture.example', '/audio/${candidate.key}.mp3'),
      ),
    );
  }
}

class _MemoryBox extends Fake implements Box {
  @override
  dynamic get(dynamic key, {dynamic defaultValue}) => defaultValue;
}

class _Backend implements MediaKitWindowsBackend {
  final positions = StreamController<Duration>.broadcast();
  final durations = StreamController<Duration>.broadcast();
  final playingEvents = StreamController<bool>.broadcast();
  final buffering = StreamController<bool>.broadcast();
  final completed = StreamController<bool>.broadcast();
  final errors = StreamController<Object>.broadcast();
  final plays = <Completer<void>>[];
  final positionsSent = <Duration>[];
  final closed = Completer<void>();
  bool active = false;
  bool disposed = false;
  Duration point = Duration.zero;

  @override
  bool get playing => active;
  @override
  Duration get position => point;
  @override
  Duration get duration => const Duration(minutes: 3);
  @override
  Stream<Duration> get positionStream => positions.stream;
  @override
  Stream<Duration> get durationStream => durations.stream;
  @override
  Stream<bool> get playingStream => playingEvents.stream;
  @override
  Stream<bool> get bufferingStream => buffering.stream;
  @override
  Stream<bool> get completedStream => completed.stream;
  @override
  Stream<Object> get errorStream => errors.stream;

  void tick(Duration value) {
    point = value;
    positionsSent.add(value);
    positions.add(value);
  }

  void failPlay(int index) {
    plays[index].completeError(StateError('公开人工异步起播错误'));
  }

  void failMedia() {
    active = false;
    errors.add(StateError('公开人工播放中断'));
  }

  @override
  Future<void> open(String url) async {
    point = Duration.zero;
    durations
      ..add(Duration.zero)
      ..add(duration);
  }

  @override
  Future<void> play() {
    final result = Completer<void>();
    plays.add(result);
    active = true;
    playingEvents.add(true);
    return result.future;
  }

  @override
  Future<void> pause() async {
    active = false;
    playingEvents.add(false);
  }

  @override
  Future<void> stop() async {
    active = false;
    point = Duration.zero;
    playingEvents.add(false);
  }

  @override
  Future<void> seek(Duration position) async => tick(position);
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> setAudioFilter(String filter) async {}
  @override
  Future<void> setSpeed(double speed) async {}
  @override
  Future<void> dispose() async {
    if (disposed) return;
    disposed = true;
    await Future.wait([
      positions.close(),
      durations.close(),
      playingEvents.close(),
      buffering.close(),
      completed.close(),
      errors.close(),
    ]);
    closed.complete();
  }
}
