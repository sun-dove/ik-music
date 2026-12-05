import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:just_audio/just_audio.dart' show ProcessingState;
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/features/player/data/playback_keep_alive_service.dart';
import 'package:mconnect/features/player/data/playback_notification_service.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/l10n/ik_playback_notice_strings.dart';
import 'package:mconnect/l10n/source_strings.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/platform/qq/qq_platform.dart';
import 'package:mconnect/video_app/ik/ik_playback_notice.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';
import 'package:mconnect/video_app/multi_source/balanced_source_planner.dart';
import 'package:mconnect/video_app/multi_source/multi_source_player.dart';
import 'package:mconnect/video_app/multi_source/source_collection.dart';
import 'package:mconnect/video_app/multi_source/source_coordinator.dart';
import 'package:mconnect/video_app/video_preferences.dart';

void _enable(MultiSourceVideoPlayerNotifier player) =>
    player.enableResilientBalancedRecovery();

const _song = Song(
  id: 'resilient-song',
  name: '人工六秒歌曲',
  platform: PlatformType.qq,
  artists: [],
  duration: Duration(minutes: 3),
);
const _nextSong = Song(
  id: 'resilient-next',
  name: '人工下一首',
  platform: PlatformType.qq,
  artists: [],
  duration: Duration(minutes: 3),
);

void main() {
  setUp(() => PlatformUtils.setDebugOverride(AppPlatform.windows));
  tearDown(() => PlatformUtils.setDebugOverride(null));

  testWidgets('RE01 新Windows作用域五秒后仍解析，六秒一次成功并清除失败组件', (tester) async {
    final fixture = await _mount(tester);
    fixture.start(_song);
    await tester.pump();
    final request = fixture.requests.single;
    expect(request.candidate.official, isFalse);
    expect(
      fixture.player.router.timeLeft!(),
      greaterThan(const Duration(seconds: 24)),
    );
    await tester.pump(const Duration(milliseconds: 5100));
    expect(request.token.isCancelled, isFalse);
    expect(fixture.player.state.isTransitioning, isTrue);
    expect(fixture.player.state.isPlaying, isFalse);
    expect(fixture.player.state.error, isNull);
    expect(fixture.audio.loads, isEmpty);
    expect(find.text('正在解析'), findsOneWidget);
    expect(find.text('正在播放'), findsNothing);
    expect(find.byType(IkPlaybackNotice), findsNothing);
    await tester.pump(const Duration(milliseconds: 900));
    request.succeed();
    await fixture.settle(tester);
    expect(fixture.requests, hasLength(1));
    expect(fixture.audio.loads, [request.url]);
    expect(fixture.player.state.isPlaying, isTrue);
    expect(fixture.player.state.isTransitioning, isFalse);
    expect(fixture.player.state.error, isNull);
    expect(fixture.view.sourceName, '人工A');
    expect(find.text('正在播放'), findsOneWidget);
    expect(find.byType(IkPlaybackNotice), findsNothing);
    for (final seconds in [1, 2]) {
      fixture.audio.tick(Duration(seconds: seconds));
      await tester.pump();
      expect(fixture.player.state.position, Duration(seconds: seconds));
    }
    expect(tester.takeException(), isNull);
    await fixture.close(tester);
  });

  testWidgets('RE02 LX八秒到期撤销候选，保留超时详情且迟到地址不加载', (tester) async {
    final fixture = await _mount(tester);
    fixture.start(_song);
    await tester.pump();
    final request = fixture.requests.single;
    await tester.pump(const Duration(milliseconds: 7900));
    expect(request.token.isCancelled, isFalse);
    expect(fixture.player.state.isTransitioning, isTrue);
    expect(fixture.audio.loads, isEmpty);
    await tester.pump(const Duration(milliseconds: 200));
    await fixture.settle(tester);
    expect(request.token.isCancelled, isTrue);
    expect(fixture.player.state.isPlaying, isFalse);
    expect(fixture.player.state.isTransitioning, isFalse);
    expect(fixture.view.details, contains(SourceStrings.timeout));
    expect(find.byType(IkPlaybackNotice), findsOneWidget);
    await tester.tap(find.text(IkPlaybackNoticeStrings.details));
    await tester.pumpAndSettle();
    expect(find.text(fixture.view.details), findsOneWidget);
    request.succeed();
    await tester.pump();
    expect(fixture.audio.loads, isEmpty);
    expect(fixture.view.sourceName, isNull);
    expect(fixture.player.state.isPlaying, isFalse);
    expect(tester.takeException(), isNull);
    await fixture.close(tester);
  });

  testWidgets('RE03 五秒后实际pause立即取消，迟到取流不加载或回填来源', (tester) async {
    final fixture = await _mount(tester);
    fixture.start(_song);
    await tester.pump();
    final request = fixture.requests.single;
    await tester.pump(const Duration(milliseconds: 5100));
    expect(request.token.isCancelled, isFalse);
    fixture.observe(fixture.player.pause);
    await fixture.settle(tester);
    expect(request.token.isCancelled, isTrue);
    request.succeed();
    await tester.pump();
    expect(fixture.player.state.isPlaying, isFalse);
    expect(fixture.player.state.isTransitioning, isFalse);
    expect(fixture.player.state.error, isNull);
    expect(fixture.audio.loads, isEmpty);
    expect(fixture.view.sourceName, isNull);
    expect(fixture.view.canContinue, isFalse);
    expect(find.byType(IkPlaybackNotice), findsNothing);
    expect(find.text('正在解析'), findsNothing);
    await fixture.close(tester);
  });

  testWidgets('RE04 五秒后实际换曲只加载新曲，旧地址迟到不覆盖', (tester) async {
    final fixture = await _mount(tester);
    fixture.start(_song);
    await tester.pump();
    final oldRequest = fixture.requests.single;
    await tester.pump(const Duration(milliseconds: 5100));
    expect(oldRequest.token.isCancelled, isFalse);
    fixture.start(_nextSong);
    await tester.pump();
    final current = fixture.requests.last;
    expect(current.song, _nextSong);
    expect(oldRequest.token.isCancelled, isTrue);
    current.succeed();
    await fixture.settle(tester);
    oldRequest.succeed();
    await tester.pump();
    expect(fixture.audio.loads, [current.url]);
    expect(fixture.player.state.currentSong, _nextSong);
    expect(fixture.player.state.isPlaying, isTrue);
    expect(fixture.player.state.error, isNull);
    expect(fixture.view.sourceName, current.candidate.name);
    expect(find.byType(IkPlaybackNotice), findsNothing);
    expect(tester.takeException(), isNull);
    await fixture.close(tester);
  });

  for (final scenario in [
    '旧调用不启用',
    'Android',
    'Linux',
    '关闭智能均衡',
    '缺少planner',
    '关闭自动切换',
    '关闭quick',
  ]) {
    testWidgets('RE05 作用域排除：$scenario保持原时限与预算', (tester) async {
      if (scenario == 'Android') {
        PlatformUtils.setDebugOverride(AppPlatform.android);
      } else if (scenario == 'Linux') {
        PlatformUtils.setDebugOverride(AppPlatform.linux);
      }
      final fixture = await _mount(
        tester,
        enable: scenario != '旧调用不启用',
        smart: scenario != '关闭智能均衡',
        planner: scenario != '缺少planner',
        autoSwitch: scenario != '关闭自动切换',
        quick: scenario != '关闭quick',
      );
      fixture.start(_song);
      await tester.pump();
      final request = fixture.requests.single;
      final remaining = fixture.player.router.timeLeft!();
      expect(
        remaining,
        lessThanOrEqualTo(Duration(seconds: scenario == '关闭quick' ? 45 : 15)),
      );
      await tester.pump(const Duration(milliseconds: 5100));
      if (scenario == '关闭quick') {
        expect(request.token.isCancelled, isFalse);
        await tester.pump(const Duration(milliseconds: 900));
        request.succeed();
        await fixture.settle(tester);
        expect(fixture.audio.loads, [request.url]);
        expect(fixture.player.state.isPlaying, isTrue);
      } else {
        expect(request.token.isCancelled, isTrue);
        expect(fixture.audio.loads, isEmpty);
        expect(fixture.player.state.isPlaying, isFalse);
      }
      expect(tester.takeException(), isNull);
      await fixture.close(tester);
    });
  }

  testWidgets('RE06 新作用域官方候选仍五秒，不能获得LX八秒窗口', (tester) async {
    final fixture = await _mount(tester, sourceFirst: false);
    fixture.start(_song);
    await tester.pump();
    final request = fixture.requests.single;
    expect(request.candidate.official, isTrue);
    await tester.pump(const Duration(milliseconds: 5100));
    await fixture.settle(tester);
    expect(request.token.isCancelled, isTrue);
    expect(fixture.audio.loads, isEmpty);
    expect(fixture.view.details, contains(SourceStrings.timeout));
    await fixture.close(tester);
  });

  testWidgets('RE07 明确拒绝仍显示原详情，不等待八秒或伪装可播放', (tester) async {
    final fixture = await _mount(tester);
    fixture.start(_song);
    await tester.pump();
    fixture.requests.single.fail(
      const SourceFailure('permission', '公开人工权限拒绝', fatal: true),
    );
    await fixture.settle(tester);
    expect(fixture.player.state.isPlaying, isFalse);
    expect(fixture.player.state.isTransitioning, isFalse);
    expect(fixture.audio.loads, isEmpty);
    expect(fixture.view.details, contains('公开人工权限拒绝'));
    expect(fixture.view.canContinue, isFalse);
    expect(find.byType(IkPlaybackNotice), findsOneWidget);
    await fixture.close(tester);
  });

  testWidgets('RE08 稳定播放后媒体故障沿旧契约有限续轮，游标不重置且可暂停', (tester) async {
    final fixture = await _mount(tester, holdEveryCandidate: true);
    fixture.start(_song);
    await tester.pump();
    final first = fixture.requests.single;
    first.succeed();
    await fixture.settle(tester);
    fixture.audio.tick(const Duration(seconds: 2));
    await tester.pump();
    expect(fixture.player.state.isPlaying, isTrue);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    final before = fixture.player.router.timeLeft!();
    fixture.audio.fail();
    await tester.pump();
    final after = fixture.player.router.timeLeft!();
    expect(after, greaterThan(before));
    expect(after, greaterThan(const Duration(seconds: 24)));
    expect(after, lessThanOrEqualTo(const Duration(seconds: 25)));
    expect(fixture.requests, hasLength(2));
    final next = fixture.requests.last;
    expect(next.candidate.key, isNot(first.candidate.key));
    expect(fixture.audio.loads, [first.url]);
    fixture.observe(fixture.player.pause);
    await fixture.settle(tester);
    expect(next.token.isCancelled, isTrue);
    next.succeed();
    await tester.pump();
    expect(fixture.audio.loads, [first.url]);
    expect(fixture.player.state.isPlaying, isFalse);
    expect(fixture.player.state.error, isNull);
    expect(tester.takeException(), isNull);
    await fixture.close(tester);
  });

  testWidgets('RE09 智能均衡启用时主动switchQuality仍保留旧十五秒与五秒', (tester) async {
    final fixture = await _mount(tester, holdEveryCandidate: true);
    fixture.start(_song);
    await tester.pump();
    final first = fixture.requests.single;
    first.succeed();
    await fixture.settle(tester);
    expect(fixture.player.state.currentSong, _song);
    expect(fixture.player.state.isPlaying, isTrue);
    fixture.observe(() => fixture.player.switchQuality(AudioLevel.high));
    await tester.pump();
    final fixed = fixture.requests.last;
    expect(fixture.requests, hasLength(2));
    expect(fixed.song, _song);
    expect(fixed.candidate.official, isFalse);
    final remaining = fixture.player.router.timeLeft!();
    expect(remaining, greaterThan(const Duration(seconds: 14)));
    expect(remaining, lessThanOrEqualTo(const Duration(seconds: 15)));
    await tester.pump(const Duration(milliseconds: 5100));
    expect(fixed.token.isCancelled, isTrue);
    expect(fixture.audio.loads, [first.url]);
    fixture.observe(fixture.player.pause);
    await tester.pump();
    for (final request in fixture.requests.skip(1)) {
      request.succeed();
    }
    await fixture.settle(tester);
    expect(fixture.audio.loads, [first.url]);
    expect(fixture.player.state.isPlaying, isFalse);
    expect(fixture.player.state.error, isNull);
    expect(tester.takeException(), isNull);
    await fixture.close(tester);
  });

  testWidgets('RE10 真实二十五秒到期显示继续，点击后按原游标续试且不自动重开', (tester) async {
    final fixture = await _mount(
      tester,
      holdEveryCandidate: true,
      realtime: true,
    );
    fixture.player.enableOfficialStandardOnTimeout();
    await tester.runAsync(() async {
      fixture.start(_song);
      await fixture.waitForRequest(0);
    });
    await tester.pump();
    final initialRemaining = fixture.player.router.timeLeft!();
    expect(initialRemaining, greaterThan(const Duration(seconds: 24)));
    expect(initialRemaining, lessThanOrEqualTo(const Duration(seconds: 25)));
    expect(find.text('正在解析'), findsOneWidget);
    expect(find.byType(IkPlaybackNotice), findsNothing);
    await tester.runAsync(
      () => fixture.probes.first.done.timeout(const Duration(seconds: 28)),
    );
    await tester.pumpAndSettle();
    final tried = fixture.requests
        .map((request) => request.candidate.key)
        .toList();
    expect(tried, hasLength(4));
    expect(tried, ['A:lossless', 'official:low', 'B:high', 'A:low']);
    expect(tried.toSet(), hasLength(tried.length));
    expect(fixture.requests[1].candidate.official, isTrue);
    expect(fixture.requests[1].candidate.quality, AudioLevel.low);
    expect(
      fixture.requests.every((request) => request.token.isCancelled),
      isTrue,
    );
    expect(fixture.player.router.timeLeft!(), lessThanOrEqualTo(Duration.zero));
    expect(fixture.player.state.isPlaying, isFalse);
    expect(fixture.player.state.isTransitioning, isFalse);
    expect(fixture.view.canContinue, isTrue);
    expect(fixture.audio.loads, isEmpty);
    expect(find.byType(IkPlaybackNotice), findsOneWidget);
    expect(find.text('继续尝试'), findsOneWidget);
    await tester.runAsync(() async {
      for (final request in fixture.requests) {
        request.succeed();
      }
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    await tester.pump();
    expect(fixture.requests, hasLength(tried.length));
    expect(fixture.audio.loads, isEmpty);
    expect(fixture.view.canContinue, isTrue);
    await tester.tap(find.text('继续尝试'));
    final next = (await tester.runAsync(
      () => fixture.waitForRequest(tried.length),
    ))!;
    await tester.pump();
    expect(tried, isNot(contains(next.candidate.key)));
    expect(next.candidate.key, 'A:high');
    expect(next.song, _song);
    expect(
      fixture.player.router.timeLeft!(),
      greaterThan(const Duration(seconds: 24)),
    );
    expect(
      fixture.player.router.timeLeft!(),
      lessThanOrEqualTo(const Duration(seconds: 25)),
    );
    expect(find.text('正在解析'), findsOneWidget);
    expect(find.byType(IkPlaybackNotice), findsNothing);
    await tester.runAsync(() async {
      next.succeed();
      await fixture.probes.last.done.timeout(const Duration(seconds: 3));
    });
    await tester.pumpAndSettle();
    expect(fixture.audio.loads, [next.url]);
    expect(fixture.player.state.isPlaying, isTrue);
    expect(fixture.player.state.error, isNull);
    expect(fixture.view.canContinue, isFalse);
    expect(fixture.view.sourceName, next.candidate.name);
    expect(find.byType(IkPlaybackNotice), findsNothing);
    expect(tester.takeException(), isNull);
    await fixture.close(tester);
  });
}

Future<_Fixture> _mount(
  WidgetTester tester, {
  bool enable = true,
  bool smart = true,
  bool planner = true,
  bool autoSwitch = true,
  bool quick = true,
  bool sourceFirst = true,
  bool holdEveryCandidate = false,
  bool realtime = false,
}) async {
  _Fixture create() => _Fixture(
    enable: enable,
    smart: smart,
    planner: planner,
    autoSwitch: autoSwitch,
    quick: quick,
    sourceFirst: sourceFirst,
    holdEveryCandidate: holdEveryCandidate,
    realtime: realtime,
  );
  final fixture = realtime
      ? (await tester.runAsync(
          () async => runZoned(
            create,
            zoneSpecification: ZoneSpecification(
              createTimer: (self, parent, zone, duration, callback) =>
                  parent.createTimer(
                    zone,
                    // VM Timer 截到整毫秒；真实截止夹具向上补齐精度，
                    // 避免末轮超时在 DateTime 截止前不足一毫秒触发。
                    Duration(
                      milliseconds:
                          (duration.inMicroseconds +
                              Duration.microsecondsPerMillisecond -
                              1) ~/
                          Duration.microsecondsPerMillisecond,
                    ),
                    callback,
                  ),
            ),
          ),
        ))!
      : create();
  addTearDown(() => fixture.close(tester));
  await tester.pumpWidget(_NoticeHost(fixture));
  return fixture;
}

class _Fixture extends ChangeNotifier {
  _Fixture({
    required bool enable,
    required bool smart,
    required bool planner,
    required bool autoSwitch,
    required bool quick,
    required bool sourceFirst,
    required bool holdEveryCandidate,
    required this.realtime,
  }) {
    settings = SourceSettings(VideoPreferences(_MemoryBox()))
      ..value = SourceCollection(
        autoSwitch: autoSwitch,
        sourceFirst: sourceFirst,
        entries: [
          for (final id in ['A', 'B'])
            SourceEntry(
              id,
              LxSourceConfig(
                name: '人工$id',
                version: '1',
                origin: Uri.parse('https://fixture.example/$id.js'),
                script: 'public-fixture',
                sha256: id,
                enabled: true,
                sources: const {
                  'tx': ['128k', '320k', 'flac', 'flac24bit'],
                },
              ),
            ),
        ],
      );
    player = MultiSourceVideoPlayerNotifier(
      settings: settings,
      router: PreparedSourceRouter(
        platformResolver: (_) => QqPlatform(),
        fixedQuality: (_) => AudioLevel.low,
      ),
      balancedPlanner: planner
          ? BalancedSourcePlanner(rotateColdSources: true)
          : null,
      smartBalancedEnabled: () => smart,
      quickSourceRecovery: quick,
      preservePlaybackOnSettingsChange: true,
      quickResolveTimeout: const Duration(seconds: 5),
      quickLoadTimeout: const Duration(seconds: 5),
      quickBudget: const Duration(seconds: 15),
      resolve: (song, candidate, token) {
        if (!holdEveryCandidate &&
            requests.any((request) => request.song == song)) {
          return Future.error(
            const SourceFailure('fixture', '公开人工后续拒绝', fatal: true),
          );
        }
        final request = _Request(song, candidate, token);
        requests.add(request);
        _requestWaiters.remove(requests.length - 1)?.complete(request);
        return request.completion.future;
      },
      onProgress: (value) {
        view = value;
        notifyListeners();
      },
      audioController: audio,
      audioControllerFactory: () => audio,
      notificationController: const NoopPlaybackNotificationController(),
      keepAliveController: const NoopPlaybackKeepAliveController(),
    );
    if (enable) _enable(player);
    unlisten = player.addListener(
      (_) => notifyListeners(),
      fireImmediately: false,
    );
  }

  final audio = _Audio();
  final executionZone = Zone.current;
  final bool realtime;
  final requests = <_Request>[];
  final _requestWaiters = <int, Completer<_Request>>{};
  final probes = <_Probe>[];
  late final SourceSettings settings;
  late final MultiSourceVideoPlayerNotifier player;
  late final void Function() unlisten;
  SourcePlaybackView view = const SourcePlaybackView();
  bool _closed = false;

  void start(Song song) => observe(() => player.playSong(song));

  void observe(Future<void> Function() action) {
    probes.add(executionZone.run(() => _Probe(action)));
  }

  Future<_Request> waitForRequest(int index) {
    if (requests.length > index) return Future.value(requests[index]);
    final waiter = _requestWaiters.putIfAbsent(index, Completer<_Request>.new);
    return waiter.future.timeout(const Duration(seconds: 3));
  }

  Future<void> settle(WidgetTester tester) async {
    for (var round = 0; round < 10; round++) {
      await tester.pump();
      if (probes.every((probe) => probe.settled)) {
        await tester.pump();
        return;
      }
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    }
    fail('已交付或已取消的播放器动作未在有界真实事件与微任务泵内收口');
  }

  Future<void> close(WidgetTester tester) async {
    if (_closed) return;
    _closed = true;
    await tester.pumpWidget(const SizedBox.shrink());
    if (realtime) {
      await tester.runAsync(() async {
        await player.pause();
        for (final request in requests) {
          request.succeed();
        }
        await Future.wait(probes.map((probe) => probe.done))
            .timeout(const Duration(seconds: 3));
        unlisten();
        player.dispose();
        settings.dispose();
        await Future<void>.delayed(Duration.zero);
      });
      super.dispose();
      await tester.pump();
      expect(probes.map((probe) => probe.error).whereType<Object>(), isEmpty);
      return;
    }
    observe(player.pause);
    for (final request in requests) {
      request.succeed();
    }
    await settle(tester);
    expect(probes.every((probe) => probe.settled), isTrue);
    expect(probes.map((probe) => probe.error).whereType<Object>(), isEmpty);
    unlisten();
    player.dispose();
    settings.dispose();
    super.dispose();
    await tester.pump();
  }
}

class _Request {
  _Request(this.song, this.candidate, this.token);
  final Song song;
  final SourceCandidate candidate;
  final CancelToken token;
  final completion = Completer<ResolvedSource>();
  String get url => 'https://media.example/${song.id}/${candidate.key}.mp3';

  void succeed() {
    if (!completion.isCompleted) {
      completion.complete(ResolvedSource(candidate, Uri.parse(url)));
    }
  }

  void fail(Object error) => completion.completeError(error);
}

class _Probe {
  _Probe(Future<void> Function() action) {
    done = Future<void>.sync(action).then<void>(
      (_) => settled = true,
      onError: (Object failure, StackTrace stack) {
        error = failure;
        settled = true;
      },
    );
  }
  bool settled = false;
  Object? error;
  late final Future<void> done;
}

class _NoticeHost extends StatelessWidget {
  const _NoticeHost(this.fixture);
  final _Fixture fixture;

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: Scaffold(
      body: ListenableBuilder(
        listenable: fixture,
        builder: (context, _) {
          final state = fixture.player.state;
          final failed =
              state.error != null && !state.isPlaying && !state.isTransitioning;
          return Column(
            children: [
              Text(
                state.isTransitioning
                    ? '正在解析'
                    : state.isPlaying
                    ? '正在播放'
                    : '未播放',
              ),
              if (failed)
                IkPlaybackNotice(
                  title: IkPlaybackNoticeStrings.failed,
                  reason: state.error!,
                  details: fixture.view.details,
                  actionLabel: '继续尝试',
                  onAction: fixture.view.canContinue
                      ? () => fixture.observe(fixture.player.continueSources)
                      : null,
                ),
            ],
          );
        },
      ),
    ),
  );
}

class _MemoryBox extends Fake implements Box {
  @override
  dynamic get(dynamic key, {dynamic defaultValue}) => defaultValue;
}

class _Audio implements PlayerAudioController {
  final positions = StreamController<Duration>.broadcast();
  final events = StreamController<AudioPlaybackState>.broadcast();
  final loads = <String>[];
  bool active = false;
  Duration current = Duration.zero;
  bool closed = false;

  @override
  bool get playing => active;
  @override
  Duration get position => current;
  @override
  double get volume => 1;
  @override
  Stream<Duration> get positionStream => positions.stream;
  @override
  Stream<Duration?> get durationStream => const Stream.empty();
  @override
  Stream<AudioPlaybackState> get playerStateStream => events.stream;
  @override
  Future<void> setUrl(String url) async {
    current = Duration.zero;
    loads.add(url);
  }

  @override
  Future<void> play() async {
    active = true;
    events.add(
      const AudioPlaybackState(
        playing: true,
        processingState: ProcessingState.ready,
      ),
    );
  }

  void tick(Duration value) {
    current = value;
    positions.add(value);
  }

  void fail() => events.addError(StateError('公开人工媒体断开'));
  @override
  Future<void> stop() async => active = false;
  @override
  Future<void> pause() async => active = false;
  @override
  Future<void> seek(Duration position) async => current = position;
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> applyEqualizer({
    required bool enabled,
    required List<double> bandGains,
  }) async {}
  @override
  Future<void> dispose() async {
    if (closed) return;
    closed = true;
    await positions.close();
    await events.close();
  }
}
