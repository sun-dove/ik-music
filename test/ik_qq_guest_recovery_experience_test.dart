import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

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
import 'package:mconnect/video_app/data/ik_qq_guest_standard_recovery.dart';
import 'package:mconnect/video_app/ik/ik_playback_notice.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';
import 'package:mconnect/video_app/multi_source/multi_source_player.dart';
import 'package:mconnect/video_app/multi_source/source_collection.dart';
import 'package:mconnect/video_app/multi_source/source_coordinator.dart';
import 'package:mconnect/video_app/playback/video_platforms.dart';
import 'package:mconnect/video_app/video_preferences.dart';

const _song = Song(
  id: 'guest-experience',
  name: '访客恢复体验夹具',
  platform: PlatformType.qq,
  artists: [],
  duration: Duration(seconds: 82),
);

class _MemoryBox extends Fake implements Box {
  @override
  dynamic get(dynamic key, {dynamic defaultValue}) => defaultValue;
}

class _Audio implements PlayerAudioController {
  final positions = StreamController<Duration>.broadcast();
  final events = StreamController<AudioPlaybackState>.broadcast();
  final loads = <String>[];
  int playCalls = 0;
  bool active = false;
  Duration currentPosition = Duration.zero;

  @override
  bool get playing => active;
  @override
  Duration get position => currentPosition;
  @override
  double get volume => 1;
  @override
  Stream<Duration> get positionStream => positions.stream;
  @override
  Stream<Duration?> get durationStream => const Stream.empty();
  @override
  Stream<AudioPlaybackState> get playerStateStream => events.stream;
  @override
  Future<void> setUrl(String url) async => loads.add(url);
  @override
  Future<void> play() async {
    playCalls++;
    active = true;
    events.add(
      const AudioPlaybackState(
        playing: true,
        processingState: ProcessingState.ready,
      ),
    );
  }

  void tick(Duration value) {
    currentPosition = value;
    positions.add(value);
  }

  @override
  Future<void> stop() async => active = false;
  @override
  Future<void> pause() async => active = false;
  @override
  Future<void> seek(Duration position) async => currentPosition = position;
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> applyEqualizer({
    required bool enabled,
    required List<double> bandGains,
  }) async {}
  @override
  Future<void> dispose() async {
    await positions.close();
    await events.close();
  }
}

class _Adapter implements HttpClientAdapter {
  _Adapter(this.fixture);

  final _Fixture fixture;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final body = options.data as Map;
    if (!body.containsKey('req_1')) {
      fixture.detailRequests++;
      if (!fixture.detailStarted.isCompleted) fixture.detailStarted.complete();
      await fixture.detailBarrier.future;
      return _json({
        'code': 0,
        'req_0': {
          'code': 0,
          'data': {
            'track_info': {
              'id': 1,
              'mid': _song.id,
              'file': {'media_mid': 'guest_experience'},
              'pay': {'pay_play': fixture.pay},
            },
          },
        },
      });
    }
    fixture.streamRequests++;
    return _json({
      'code': 0,
      'req_0': {
        'code': 0,
        'data': {
          'sip': ['https://guest.qqmusic.qq.com/'],
        },
      },
      'req_1': {
        'code': 0,
        'data': {
          'sip': [],
          'midurlinfo': [
            {
              'result': 0,
              'songmid': _song.id,
              'purl': 'M500guest_experience.mp3?opaque=fixture',
              'br': 128000,
            },
          ],
        },
      },
    });
  }

  @override
  void close({bool force = false}) => fixture.closedClients++;
}

ResponseBody _json(Object value) => ResponseBody.fromString(
  jsonEncode(value),
  200,
  headers: {
    Headers.contentTypeHeader: [Headers.jsonContentType],
  },
);

class _Fixture extends ChangeNotifier {
  _Fixture() {
    settings = SourceSettings(VideoPreferences(_MemoryBox()))
      ..value = SourceCollection(
        autoSwitch: true,
        sourceFirst: true,
        entries: [
          SourceEntry(
            'waiting-source',
            LxSourceConfig(
              name: '等待备用源',
              version: '1',
              origin: Uri.parse('https://fixture.example/source.js'),
              script: 'fixture',
              sha256: 'fixture',
              sources: const {
                'tx': ['128k'],
              },
              enabled: true,
            ),
          ),
        ],
      );
    recovery = IkQqGuestStandardRecovery(
      resolve: (_, _, _) async {
        originalCalls++;
        throw const SourceFailure('url', SourceStrings.invalidUrl);
      },
      session: () => const IkQqGuestSession(
        authenticated: false,
        complete: false,
        busy: false,
        epoch: 0,
        revision: 1,
      ),
      httpClientAdapter: () => _Adapter(this),
      onResolved: evidence.add,
    );
    player = MultiSourceVideoPlayerNotifier(
      settings: settings,
      router: PreparedSourceRouter(
        platformResolver: (_) => QqPlatform(),
        fixedQuality: (_) => AudioLevel.low,
      ),
      quickSourceRecovery: true,
      quickBudget: const Duration(seconds: 2),
      quickResolveTimeout: const Duration(seconds: 3),
      quickLoadTimeout: const Duration(seconds: 2),
      preservePlaybackOnSettingsChange: true,
      resolve: (song, candidate, token) {
        if (!candidate.official) {
          return token.whenCancel.then<ResolvedSource>(
            (_) => throw token.cancelError!,
          );
        }
        return recovery.resolveStandard(
          song,
          candidate,
          token,
          windows: true,
          smartBalanced: true,
        );
      },
      onProgress: (next) {
        view = next;
        notifyListeners();
      },
      audioController: audio,
      audioControllerFactory: () => audio,
      notificationController: const NoopPlaybackNotificationController(),
      keepAliveController: const NoopPlaybackKeepAliveController(),
    );
    unlisten = player.addListener(
      (_) => notifyListeners(),
      fireImmediately: false,
    );
  }

  final audio = _Audio();
  final executionZone = Zone.current;
  final detailStarted = Completer<void>();
  final detailBarrier = Completer<void>();
  final evidence = <VideoStreamInfo>[];
  late final SourceSettings settings;
  late final MultiSourceVideoPlayerNotifier player;
  late final IkQqGuestStandardRecovery recovery;
  late final void Function() unlisten;
  SourcePlaybackView view = const SourcePlaybackView();
  int pay = 0;
  int originalCalls = 0;
  int detailRequests = 0;
  int streamRequests = 0;
  int closedClients = 0;
  Future<void>? action;
  bool _closed = false;

  void activate(bool continueSources) {
    action = executionZone.run(
      () => continueSources ? player.continueSources() : player.playSong(_song),
    );
    unawaited(action);
  }

  Future<void> close(WidgetTester tester) async {
    if (_closed) return;
    await tester.pumpWidget(const SizedBox.shrink());
    dispose();
    await tester.runAsync(() async {
      await action;
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pump();
  }

  @override
  void dispose() {
    if (_closed) return;
    _closed = true;
    if (!detailBarrier.isCompleted) detailBarrier.complete();
    unlisten();
    player.dispose();
    settings.dispose();
    super.dispose();
  }
}

class _NoticeHost extends StatelessWidget {
  const _NoticeHost(this.fixture);

  final _Fixture fixture;

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: Scaffold(
      body: Center(
        child: ListenableBuilder(
          listenable: fixture,
          builder: (context, _) {
            final state = fixture.player.state;
            final source = fixture.view;
            final failed =
                state.error?.isNotEmpty == true &&
                !state.isPlaying &&
                !state.isTransitioning &&
                !source.busy;
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  state.isTransitioning
                      ? '正在切换'
                      : state.isPlaying
                      ? '正在播放'
                      : '未播放',
                  key: const ValueKey('guest-experience-state'),
                ),
                if (failed)
                  IkPlaybackNotice(
                    title: source.canContinue
                        ? IkPlaybackNoticeStrings.pending
                        : IkPlaybackNoticeStrings.failed,
                    reason: state.error!,
                    details: source.details,
                    actionLabel: source.canContinue
                        ? IkPlaybackNoticeStrings.continueTrying
                        : '重试',
                    onAction: () => fixture.activate(source.canContinue),
                  ),
              ],
            );
          },
        ),
      ),
    ),
  );
}

Future<_Fixture> _mountWaiting(WidgetTester tester) async {
  final fixture = (await tester.runAsync(() async => _Fixture()))!;
  addTearDown(() => fixture.close(tester));
  try {
    await tester.pumpWidget(_NoticeHost(fixture));
    await tester.runAsync(() => fixture.player.playSong(_song));
    await tester.pump();
    expect(fixture.player.state.isPlaying, isFalse);
    expect(fixture.player.state.isTransitioning, isFalse);
    expect(fixture.view.canContinue, isTrue);
    expect(find.text(IkPlaybackNoticeStrings.pending), findsOneWidget);
    expect(find.text(IkPlaybackNoticeStrings.continueTrying), findsOneWidget);
    expect(fixture.detailRequests, 0);
    return fixture;
  } catch (_) {
    await fixture.close(tester);
    rethrow;
  }
}

Future<void> _continue(WidgetTester tester, _Fixture fixture) async {
  await tester.tap(find.text(IkPlaybackNoticeStrings.continueTrying));
  await tester.runAsync(() async {
    await fixture.detailStarted.future.timeout(const Duration(seconds: 5));
  });
  await tester.pump();
  expect(fixture.detailStarted.isCompleted, isTrue);
  expect(fixture.player.state.isTransitioning, isTrue);
  expect(fixture.player.state.isPlaying, isFalse);
  expect(fixture.audio.playCalls, 0);
  expect(find.text(IkPlaybackNoticeStrings.pending), findsNothing);
  expect(find.text(IkPlaybackNoticeStrings.continueTrying), findsNothing);
  expect(find.text('正在切换'), findsOneWidget);
}

Future<void> _finish(WidgetTester tester, _Fixture fixture) async {
  await tester.runAsync(() async {
    fixture.detailBarrier.complete();
    await fixture.action;
  });
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => PlatformUtils.setDebugOverride(AppPlatform.windows));
  tearDown(() => PlatformUtils.setDebugOverride(null));

  testWidgets('E01 继续后访客恢复进入真实播放器状态，旧错误和继续提示消失', (tester) async {
    final fixture = await _mountWaiting(tester);
    try {
      await _continue(tester, fixture);
      await _finish(tester, fixture);

      expect(fixture.originalCalls, 1);
      expect(fixture.detailRequests, 1);
      expect(fixture.streamRequests, 1);
      expect(fixture.closedClients, 1);
      expect(
        fixture.audio.loads.single,
        startsWith('https://guest.qqmusic.qq.com/'),
      );
      expect(fixture.audio.playCalls, 1);
      expect(fixture.player.state.isPlaying, isTrue);
      expect(fixture.player.state.isTransitioning, isFalse);
      expect(fixture.player.state.error, isNull);
      expect(fixture.view.canContinue, isFalse);
      expect(fixture.view.sourceName, 'QQ音乐');
      expect(find.text('正在播放'), findsOneWidget);
      expect(find.byType(IkPlaybackNotice), findsNothing);
      expect(find.text(IkPlaybackNoticeStrings.continueTrying), findsNothing);
      for (final seconds in [1, 2]) {
        fixture.audio.tick(Duration(seconds: seconds));
        await tester.pump();
        expect(fixture.player.state.position, Duration(seconds: seconds));
      }
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.close(tester);
    }
  });

  testWidgets('E02 免费资格拒绝显示真实失败详情，不假显示播放或继续', (tester) async {
    final fixture = await _mountWaiting(tester);
    try {
      fixture.pay = 1;
      await _continue(tester, fixture);
      await _finish(tester, fixture);

      expect(fixture.detailRequests, 1);
      expect(fixture.streamRequests, 0);
      expect(fixture.audio.loads, isEmpty);
      expect(fixture.audio.playCalls, 0);
      expect(fixture.player.state.isPlaying, isFalse);
      expect(fixture.player.state.isTransitioning, isFalse);
      expect(fixture.player.state.error, isNotEmpty);
      expect(fixture.view.canContinue, isFalse);
      expect(fixture.evidence, isEmpty);
      expect(find.text(IkPlaybackNoticeStrings.failed), findsOneWidget);
      expect(find.text('正在播放'), findsNothing);
      expect(find.text(IkPlaybackNoticeStrings.continueTrying), findsNothing);
      await tester.tap(find.text(IkPlaybackNoticeStrings.details));
      await tester.pumpAndSettle();
      expect(find.text(IkPlaybackNoticeStrings.detailsTitle), findsOneWidget);
      expect(find.text(fixture.view.details), findsOneWidget);
      expect(fixture.view.details, contains('QQ音乐 · 标准'));
      expect(fixture.closedClients, 1);
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.close(tester);
    }
  });

  testWidgets('E03 访客详情期间暂停取消，迟到结果不加载或残留旧来源', (tester) async {
    final fixture = await _mountWaiting(tester);
    try {
      await _continue(tester, fixture);
      await tester.runAsync(() => fixture.player.pause());
      await _finish(tester, fixture);

      expect(fixture.player.state.isPlaying, isFalse);
      expect(fixture.player.state.isTransitioning, isFalse);
      expect(fixture.player.state.error, isNull);
      expect(fixture.view.sourceName, isNull);
      expect(fixture.view.details, isEmpty);
      expect(fixture.view.canContinue, isFalse);
      expect(fixture.streamRequests, 0);
      expect(fixture.evidence, isEmpty);
      expect(fixture.audio.loads, isEmpty);
      expect(fixture.audio.playCalls, 0);
      expect(find.byType(IkPlaybackNotice), findsNothing);
      expect(find.text('正在播放'), findsNothing);
      expect(fixture.closedClients, 1);
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.close(tester);
    }
  });
}
