import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:just_audio/just_audio.dart' show ProcessingState;
import 'package:mconnect/core/network/platform_http.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/features/player/data/playback_keep_alive_service.dart';
import 'package:mconnect/features/player/data/playback_notification_service.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/l10n/ik_playback_notice_strings.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/data/ik_qq_authenticated_playback_api.dart';
import 'package:mconnect/video_app/data/ik_qq_guest_standard_recovery.dart';
import 'package:mconnect/video_app/ik/ik_playback_notice.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';
import 'package:mconnect/video_app/multi_source/balanced_source_planner.dart';
import 'package:mconnect/video_app/multi_source/multi_source_player.dart';
import 'package:mconnect/video_app/multi_source/quick_source_transport.dart';
import 'package:mconnect/video_app/multi_source/source_collection.dart';
import 'package:mconnect/video_app/multi_source/source_coordinator.dart';
import 'package:mconnect/video_app/multi_source/source_service.dart';
import 'package:mconnect/video_app/playback/video_platforms.dart';
import 'package:mconnect/video_app/video_preferences.dart';

const _song = Song(
  id: 'account-experience',
  name: '账户补址体验夹具',
  platform: PlatformType.qq,
  artists: [],
  duration: Duration(seconds: 82),
);
const _cookie =
    'qqmusic_uin=321; qm_keyst=account-experience-key; '
    'qqmusic_encrypt_uin=account-experience-encrypted';
const _purl =
    'M500account_experience.mp3?vkey=account-experience-signature'
    '&opaque=keep%2Bbytes';

class _MemoryBox extends Fake implements Box {
  @override
  dynamic get(dynamic key, {dynamic defaultValue}) => defaultValue;
}

class _NoScripts extends Fake implements LxSourceEngine {}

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
    final modules = body.entries.where((entry) => entry.value is Map);
    final dispatch = modules.where(
      (entry) => entry.value['module'] == 'CDN.SrfCdnDispatchServer',
    );
    if (dispatch.isNotEmpty) {
      fixture.dispatchRequests.add(options);
      if (!fixture.dispatchStarted.isCompleted) {
        fixture.dispatchStarted.complete();
      }
      await fixture.dispatchBarrier.future;
      fixture.dispatchReturned.complete();
      return _json({
        'code': 0,
        dispatch.single.key: {
          'code': 0,
          'data': {
            'sip': ['http://authenticated.qqmusic.qq.com/'],
          },
        },
      });
    }
    final stream = modules.where(
      (entry) => entry.value['module'] == 'music.vkey.GetVkey',
    );
    if (stream.isNotEmpty) {
      fixture.streamRequests.add(options);
      return _json({
        'code': 0,
        stream.single.key: {
          'code': 0,
          'data': {
            'sip': [],
            'midurlinfo': [
              {
                'result': fixture.authorized ? 0 : 1,
                'songmid': _song.id,
                'filename': 'M500account_experience.mp3',
                'purl': _purl,
                'vkey': 'account-experience-signature',
                'br': 128000,
              },
            ],
          },
        },
      });
    }
    fixture.detailRequests++;
    return _json({
      'code': 0,
      'req_0': {
        'code': 0,
        'data': {
          'track_info': {
            'id': 1,
            'mid': _song.id,
            'file': {'media_mid': 'account_experience'},
            'pay': {'pay_play': 1},
          },
        },
      },
    });
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(Object value) => ResponseBody.fromString(
  jsonEncode(value),
  200,
  headers: {
    Headers.contentTypeHeader: [Headers.jsonContentType],
  },
);

class _Fixture extends ChangeNotifier {
  _Fixture({this.authorized = true}) {
    dio = createPlatformDio(
      platform: PlatformType.qq,
      headers: {
        'Referer': 'https://y.qq.com/',
        'Origin': 'https://y.qq.com',
        'X-Account-Fixture': 'same-client',
      },
      onSessionExpired: (_) {},
    )..httpClientAdapter = _Adapter(this);
    QuickSourceTransport.install(dio);
    api = IkQqAuthenticatedPlaybackApi(dio: dio, session: snapshot)
      ..restoreCookie(_cookie);
    platform = VideoQqPlatform(
      api: api,
      onResolved: (info) =>
          api.publishAuthenticatedResolution(() => evidence.add(info)),
    );
    service = MultiSourceService(
      platformResolver: (_) => platform,
      engine: _NoScripts(),
      officialResolve: (song, candidate, token) =>
          api.withPublicStandardPlayback(
            token,
            () => platform.getSongUrl(song.id, quality: candidate.quality),
          ),
      streamInfo: (_) => evidence.lastOrNull,
    );
    recovery = IkQqGuestStandardRecovery(
      resolve: (song, candidate, token) =>
          service.resolve(song, candidate, token),
      session: snapshot,
      httpClientAdapter: () {
        guestClients++;
        throw StateError('已认证账户不允许创建访客客户端');
      },
    );
    settings = SourceSettings(VideoPreferences(_MemoryBox()))
      ..value = SourceCollection(
        autoSwitch: true,
        sourceFirst: true,
        entries: [
          SourceEntry(
            'backup',
            LxSourceConfig(
              name: '超时备用源',
              version: '1',
              origin: Uri.parse('https://fixture.example/source.js'),
              script: 'fixture',
              sha256: 'fixture',
              sources: const {
                'tx': ['flac', '320k', '128k'],
              },
              enabled: true,
            ),
          ),
        ],
      );
    player = MultiSourceVideoPlayerNotifier(
      settings: settings,
      smartBalancedEnabled: () => true,
      balancedPlanner: BalancedSourcePlanner(rotateColdSources: true),
      router: PreparedSourceRouter(
        platformResolver: (_) => platform,
        fixedQuality: (_) => AudioLevel.high,
      ),
      quickSourceRecovery: true,
      quickBudget: const Duration(seconds: 5),
      quickResolveTimeout: const Duration(seconds: 3),
      quickLoadTimeout: const Duration(seconds: 2),
      preservePlaybackOnSettingsChange: true,
      resolve: (song, candidate, token) async {
        attempts.add(candidate.key);
        if (!candidate.official) {
          if (candidate.quality == AudioLevel.lossless) {
            throw TimeoutException('备用无损解析超时');
          }
          throw const SourceFailure('unavailable', '夹具其他档不可用');
        }
        if (candidate.quality != AudioLevel.low) {
          throw const SourceFailure('unavailable', '夹具其他档不可用');
        }
        return api.withAuthenticatedStandardPlayback(
          song,
          candidate,
          token,
          () => recovery.resolveStandard(
            song,
            candidate,
            token,
            windows: true,
            smartBalanced: true,
          ),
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
    )..enableOfficialStandardOnTimeout();
    unlisten = player.addListener(
      (_) => notifyListeners(),
      fireImmediately: false,
    );
  }

  final audio = _Audio();
  final executionZone = Zone.current;
  final dispatchStarted = Completer<void>();
  final dispatchBarrier = Completer<void>();
  final dispatchReturned = Completer<void>();
  final streamRequests = <RequestOptions>[];
  final dispatchRequests = <RequestOptions>[];
  final evidence = <VideoStreamInfo>[];
  final attempts = <String>[];
  late final Dio dio;
  late final IkQqAuthenticatedPlaybackApi api;
  late final VideoQqPlatform platform;
  late final MultiSourceService service;
  late final IkQqGuestStandardRecovery recovery;
  late final SourceSettings settings;
  late final MultiSourceVideoPlayerNotifier player;
  late final void Function() unlisten;
  SourcePlaybackView view = const SourcePlaybackView();
  bool authorized;
  int detailRequests = 0;
  int guestClients = 0;
  Future<void>? action;
  bool _closed = false;

  IkQqGuestSession snapshot() => IkQqGuestSession(
    authenticated: true,
    complete: api.hasCompleteMusicSession,
    busy: false,
    epoch: 3,
    revision: api.personalDailySessionChanges.value,
  );

  void activate() {
    action = executionZone.run(() => player.playSong(_song));
    unawaited(action);
  }

  Future<void> close(WidgetTester tester) async {
    if (_closed) return;
    await tester.pumpWidget(const SizedBox.shrink());
    dispose();
    await tester.runAsync(() async {
      await action;
      if (dispatchStarted.isCompleted) await dispatchReturned.future;
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pump();
  }

  @override
  void dispose() {
    if (_closed) return;
    _closed = true;
    if (!dispatchBarrier.isCompleted) dispatchBarrier.complete();
    unlisten();
    player.dispose();
    dio.close(force: true);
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
                    onAction: fixture.activate,
                  ),
              ],
            );
          },
        ),
      ),
    ),
  );
}

Future<_Fixture> _mount(WidgetTester tester, {bool authorized = true}) async {
  final fixture = (await tester.runAsync(
    () async => _Fixture(authorized: authorized),
  ))!;
  addTearDown(() => fixture.close(tester));
  await tester.pumpWidget(_NoticeHost(fixture));
  expect(fixture.snapshot().authenticated, isTrue);
  expect(fixture.snapshot().complete, isTrue);
  return fixture;
}

Future<void> _waitForDispatch(WidgetTester tester, _Fixture fixture) async {
  final started = await tester.runAsync(
    () => Future.any([
      fixture.dispatchStarted.future.then((_) => true),
      fixture.action!.then((_) => false),
    ]).timeout(const Duration(seconds: 5)),
  );
  expect(started, isTrue, reason: '合法账户缺址应进入同账户调度，而非提前结束旧链');
  await tester.pump();
  expect(fixture.attempts, ['backup:lossless', 'official:low']);
  expect(fixture.player.state.isTransitioning, isTrue);
  expect(fixture.player.state.isPlaying, isFalse);
  expect(fixture.audio.loads, isEmpty);
  expect(fixture.audio.playCalls, 0);
  expect(find.text('正在切换'), findsOneWidget);
  expect(find.byType(IkPlaybackNotice), findsNothing);
}

Future<void> _finish(WidgetTester tester, _Fixture fixture) async {
  await tester.runAsync(() async {
    fixture.dispatchBarrier.complete();
    await fixture.action;
    await fixture.dispatchReturned.future;
    await Future<void>.delayed(Duration.zero);
  });
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => PlatformUtils.setDebugOverride(AppPlatform.windows));
  tearDown(() => PlatformUtils.setDebugOverride(null));

  testWidgets('C2-E01 重试时备用无损超时后账户标准补址，旧失败提示消失', (tester) async {
    final fixture = await _mount(tester, authorized: false);
    try {
      await tester.runAsync(() async {
        fixture.activate();
        await fixture.action;
      });
      await tester.pumpAndSettle();
      expect(find.text(IkPlaybackNoticeStrings.failed), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      expect(fixture.player.state.error, isNotEmpty);
      expect(fixture.audio.playCalls, 0);
      expect(fixture.dispatchRequests, isEmpty);
      fixture.authorized = true;
      fixture.attempts.clear();
      fixture.streamRequests.clear();
      fixture.evidence.clear();

      await tester.tap(find.text('重试'));
      await _waitForDispatch(tester, fixture);
      expect(fixture.player.state.error, isNull);
      await _finish(tester, fixture);

      expect(fixture.streamRequests, hasLength(1));
      expect(fixture.dispatchRequests, hasLength(1));
      final stream = fixture.streamRequests.single;
      final dispatch = fixture.dispatchRequests.single;
      expect((stream.data as Map).containsKey('req_0'), isFalse);
      expect((dispatch.data as Map).containsKey('req_1'), isFalse);
      expect(dispatch.data['comm'], stream.data['comm']);
      expect(identical(dispatch.cancelToken, stream.cancelToken), isTrue);
      expect(stream.headers['cookie'], _cookie);
      expect(dispatch.headers['cookie'], _cookie);
      expect(dispatch.headers['X-Account-Fixture'], 'same-client');
      expect(fixture.api.cookie, _cookie);
      expect(fixture.guestClients, 0);
      expect(fixture.audio.loads, [
        'https://authenticated.qqmusic.qq.com/$_purl',
      ]);
      expect(fixture.audio.playCalls, 1);
      expect(fixture.player.state.isPlaying, isTrue);
      expect(fixture.player.state.isTransitioning, isFalse);
      expect(fixture.player.state.error, isNull);
      expect(fixture.view.sourceName, 'QQ音乐');
      expect(fixture.view.canContinue, isFalse);
      expect(fixture.evidence, hasLength(1));
      expect(find.text('正在播放'), findsOneWidget);
      expect(find.byType(IkPlaybackNotice), findsNothing);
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

  testWidgets('C2-E02 调度等待期间暂停，迟到响应不播放或写入来源证据', (tester) async {
    final fixture = await _mount(tester);
    try {
      fixture.activate();
      await _waitForDispatch(tester, fixture);
      await tester.runAsync(() => fixture.player.pause());
      await _finish(tester, fixture);

      expect(fixture.dispatchRequests, hasLength(1));
      expect(fixture.guestClients, 0);
      expect(fixture.api.cookie, _cookie);
      expect(fixture.audio.loads, isEmpty);
      expect(fixture.audio.playCalls, 0);
      expect(fixture.evidence, isEmpty);
      expect(fixture.player.state.isPlaying, isFalse);
      expect(fixture.player.state.isTransitioning, isFalse);
      expect(fixture.player.state.error, isNull);
      expect(fixture.view.sourceName, isNull);
      expect(fixture.view.details, isEmpty);
      expect(fixture.view.canContinue, isFalse);
      expect(find.byType(IkPlaybackNotice), findsNothing);
      expect(find.text('正在播放'), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.close(tester);
    }
  });

  testWidgets('C2-E03 服务端单项拒绝不补调度，不假播放并显示真实失败详情', (tester) async {
    final fixture = await _mount(tester, authorized: false);
    try {
      await tester.runAsync(() async {
        fixture.activate();
        await fixture.action;
      });
      await tester.pumpAndSettle();

      expect(fixture.attempts.take(2), ['backup:lossless', 'official:low']);
      expect(fixture.streamRequests, hasLength(1));
      expect(fixture.dispatchRequests, isEmpty);
      expect(fixture.guestClients, 0);
      expect(fixture.evidence, isEmpty);
      expect(fixture.api.cookie, _cookie);
      expect(fixture.audio.loads, isEmpty);
      expect(fixture.audio.playCalls, 0);
      expect(fixture.player.state.isPlaying, isFalse);
      expect(fixture.player.state.isTransitioning, isFalse);
      expect(fixture.player.state.error, isNotEmpty);
      expect(fixture.view.canContinue, isFalse);
      expect(find.text(IkPlaybackNoticeStrings.failed), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      expect(find.text(IkPlaybackNoticeStrings.continueTrying), findsNothing);
      expect(find.text('正在播放'), findsNothing);
      await tester.tap(find.text(IkPlaybackNoticeStrings.details));
      await tester.pumpAndSettle();
      expect(find.text(IkPlaybackNoticeStrings.detailsTitle), findsOneWidget);
      expect(find.text(fixture.view.details), findsOneWidget);
      expect(fixture.view.details, contains('QQ音乐 · 标准'));
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.close(tester);
    }
  });
}
