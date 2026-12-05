import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/core/network/platform_http.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/platform/base/platform_registry.dart';
import 'package:mconnect/platform/qq/qq_endpoints.dart';
import 'package:mconnect/video_app/data/ik_qq_authenticated_playback_api.dart';
import 'package:mconnect/video_app/data/ik_qq_guest_standard_recovery.dart';
import 'package:mconnect/video_app/data/video_auth_notifier.dart';
import 'package:mconnect/video_app/data/video_session_http.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';
import 'package:mconnect/video_app/multi_source/quick_source_transport.dart';
import 'package:mconnect/video_app/multi_source/source_coordinator.dart';
import 'package:mconnect/video_app/multi_source/source_service.dart';
import 'package:mconnect/video_app/playback/video_platforms.dart';

const _song = Song(
  id: 'account-session-race',
  name: '账户入队竞态夹具',
  platform: PlatformType.qq,
  artists: [],
);
const _candidate = SourceCandidate(
  id: 'official',
  name: 'QQ音乐',
  quality: AudioLevel.low,
  official: true,
);

String _cookie(String account) =>
    'qqmusic_uin=$account; qm_keyst=race-key-$account; '
    'qqmusic_encrypt_uin=race-encrypted-$account';

class _NoScripts extends Fake implements LxSourceEngine {}

class _Adapter implements HttpClientAdapter {
  _Adapter(this.fixture);

  final _Fixture fixture;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.path == QqEndpoints.profileHomepage) {
      return _json({
        'code': 0,
        'data': {
          'creator': {'nick': '离线合成账号'},
        },
      });
    }
    final body = options.data as Map;
    if (_dispatch(options)) {
      fixture.dispatchRequests.add(options);
      fixture.dispatchStarted.complete();
      if (fixture.waitForResponse) await fixture.responseRelease.future;
      return _json({}, status: 401);
    }
    if (body.containsKey('req_1')) {
      fixture.streamRequests.add(options);
      return _json({
        'code': 0,
        'req_1': {
          'code': 0,
          'data': {
            'sip': [],
            'midurlinfo': [
              {
                'result': 0,
                'songmid': _song.id,
                'filename': 'M500account_session_race.mp3',
                'purl': 'M500account_session_race.mp3?vkey=offline-race-key',
                'vkey': 'offline-race-key',
              },
            ],
          },
        },
      });
    }
    return _json({
      'code': 0,
      'req_0': {
        'code': 0,
        'data': {
          'track_info': {
            'id': 1,
            'mid': _song.id,
            'file': {'media_mid': 'account_session_race'},
            'pay': {'pay_play': 1},
          },
        },
      },
    });
  }

  @override
  void close({bool force = false}) {}
}

bool _dispatch(RequestOptions options) {
  final body = options.data;
  final request = body is Map ? body['req_0'] : null;
  return request is Map && request['module'] == 'CDN.SrfCdnDispatchServer';
}

ResponseBody _json(Object body, {int status = 200}) => ResponseBody.fromString(
  jsonEncode(body),
  status,
  headers: {
    Headers.contentTypeHeader: [Headers.jsonContentType],
  },
);

class _Fixture {
  _Fixture({this.waitInQueue = false, this.waitForResponse = false}) {
    FlutterSecureStorage.setMockInitialValues(stored);
    for (final key in ['cookie_qq', 'user_qq']) {
      secureStorage.registerListener(
        key: key,
        listener: (value) {
          if (value == null) deletedKeys.add(key);
        },
      );
    }
    dio = createPlatformDio(
      platform: PlatformType.qq,
      onSessionExpired: legacyNotices.add,
    )..httpClientAdapter = _Adapter(this);
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          if (_dispatch(options) && waitInQueue) {
            queuedRequest = options;
            dispatchQueued.complete();
            await queueRelease.future;
          }
          handler.next(options);
        },
      ),
    );
    api = IkQqAuthenticatedPlaybackApi(dio: dio, session: snapshot);
    platform = VideoQqPlatform(
      api: api,
      onResolved: (info) =>
          api.publishAuthenticatedResolution(() => evidence.add(info)),
    );
    PlatformRegistry.register(platform);
    auth = VideoAuthNotifier(
      platformResolver: (_) => platform,
      platforms: const [],
    );
    attachVideoSessionGuard(dio, PlatformType.qq, auth);
    QuickSourceTransport.install(dio);
    service = MultiSourceService(
      platformResolver: (_) => platform,
      engine: _NoScripts(),
      officialResolve: (song, candidate, token) =>
          api.withPublicStandardPlayback(
            token,
            () => platform.getSongUrl(song.id, quality: candidate.quality),
          ),
    );
  }

  final bool waitInQueue, waitForResponse;
  final stored = <String, String>{};
  final secureStorage = const FlutterSecureStorage();
  final deletedKeys = <String>[];
  final legacyNotices = <PlatformType>[];
  final evidence = <VideoStreamInfo>[];
  final streamRequests = <RequestOptions>[];
  final dispatchRequests = <RequestOptions>[];
  final dispatchQueued = Completer<void>();
  final queueRelease = Completer<void>();
  final dispatchStarted = Completer<void>();
  final responseRelease = Completer<void>();
  final token = CancelToken();
  late final Dio dio;
  late final IkQqAuthenticatedPlaybackApi api;
  late final VideoQqPlatform platform;
  late final VideoAuthNotifier auth;
  late final MultiSourceService service;
  RequestOptions? queuedRequest;
  Future<Object?>? action;

  IkQqGuestSession snapshot() => IkQqGuestSession(
    authenticated: auth.state.isLoggedIn(PlatformType.qq),
    complete: api.hasCompleteMusicSession,
    busy:
        auth.state.isLoading ||
        auth.isPersonalDailyAuthChanging(PlatformType.qq),
    epoch: auth.sessionEpoch(PlatformType.qq),
    revision: api.personalDailySessionChanges.value,
  );

  Future<void> login(String account) async {
    api.restoreCookie(_cookie(account));
    final user = await auth.onQrLoginSuccess(PlatformType.qq);
    expect(user?.id, account);
    expect(snapshot().authenticated, isTrue);
    expect(snapshot().complete, isTrue);
    expect(snapshot().busy, isFalse);
  }

  void start() {
    action = _capture(
      QuickSourceTransport.run(
        token,
        () => api.withAuthenticatedStandardPlayback(
          _song,
          _candidate,
          token,
          () => service.resolve(_song, _candidate, token),
          windows: true,
          smartBalanced: true,
        ),
        failedHosts: <String>{},
        timeout: const Duration(seconds: 8),
      ),
    );
  }

  Future<void> waitFor(Completer<void> phase) async {
    expect(
      await Future.any([
        phase.future.then((_) => true),
        action!.then((_) => false),
      ]).timeout(const Duration(seconds: 5)),
      isTrue,
      reason: '必须实际到达受控调度阶段，不能用提前失败替代竞态',
    );
  }

  Future<void> close() async {
    token.cancel();
    if (!queueRelease.isCompleted) queueRelease.complete();
    if (!responseRelease.isCompleted) responseRelease.complete();
    await action;
    dio.close(force: true);
    auth.dispose();
    for (final key in ['cookie_qq', 'user_qq']) {
      secureStorage.unregisterAllListenersForKey(key: key);
    }
  }
}

Future<Object?> _capture(Future<ResolvedSource> request) async {
  try {
    await request;
    return null;
  } catch (error) {
    return error;
  }
}

void _expectNewAccount(_Fixture fixture, Object? error, int dispatches) {
  expect(
    {
      '错误分类': error == null ? null : sourceFailure(error).code,
      '调度适配器调用数': fixture.dispatchRequests.length,
      '新账号': fixture.auth.state.userFor(PlatformType.qq)?.id,
      '已连接': fixture.auth.state.isLoggedIn(PlatformType.qq),
      '失效通知数': fixture.auth.state.expiryNoticeId,
      '会话删除数': fixture.deletedKeys.length,
      '新凭据仍在内存存储': fixture.stored['cookie_qq'] == _cookie('202'),
      '新用户仍在内存存储': fixture.stored['user_qq']?.contains('202') == true,
      '全局来源证据数': fixture.evidence.length,
    },
    {
      '错误分类': 'requestCancelled',
      '调度适配器调用数': dispatches,
      '新账号': '202',
      '已连接': true,
      '失效通知数': 0,
      '会话删除数': 0,
      '新凭据仍在内存存储': true,
      '新用户仍在内存存储': true,
      '全局来源证据数': 0,
    },
  );
  expect(fixture.api.cookie, _cookie('202'));
  expect(fixture.legacyNotices, isEmpty);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('C2-R01 调度入队后换账号，发送前取消且旧401不能删除新会话', () async {
    final fixture = _Fixture(waitInQueue: true);
    addTearDown(fixture.close);
    await fixture.login('101');
    final previousEpoch = fixture.auth.sessionEpoch(PlatformType.qq);
    fixture.start();
    await fixture.waitFor(fixture.dispatchQueued);

    expect(fixture.streamRequests, hasLength(1));
    expect(fixture.dispatchRequests, isEmpty);
    expect(fixture.queuedRequest!.headers['cookie'], _cookie('101'));
    expect(fixture.queuedRequest!.data['comm']['uin'], '101');
    await fixture.login('202');
    expect(fixture.auth.sessionEpoch(PlatformType.qq), previousEpoch + 1);
    fixture.queueRelease.complete();
    final error = await fixture.action;

    _expectNewAccount(fixture, error, 0);
  });

  test('C2-R02 调度已发送后换账号，旧响应401保留原纪元且不删除新会话', () async {
    final fixture = _Fixture(waitForResponse: true);
    addTearDown(fixture.close);
    await fixture.login('101');
    final previousEpoch = fixture.auth.sessionEpoch(PlatformType.qq);
    fixture.start();
    await fixture.waitFor(fixture.dispatchStarted);

    expect(fixture.streamRequests, hasLength(1));
    expect(fixture.dispatchRequests, hasLength(1));
    expect(
      fixture.dispatchRequests.single.extra['video.sessionEpoch.qq'],
      previousEpoch,
    );
    expect(fixture.dispatchRequests.single.headers['cookie'], _cookie('101'));
    await fixture.login('202');
    expect(fixture.auth.sessionEpoch(PlatformType.qq), previousEpoch + 1);
    fixture.responseRelease.complete();
    final error = await fixture.action;

    _expectNewAccount(fixture, error, 1);
  });
}
