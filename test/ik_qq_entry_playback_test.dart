import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/core/network/api_exception.dart';
import 'package:mconnect/core/network/platform_http.dart';
import 'package:mconnect/core/storage/session_storage.dart';
import 'package:mconnect/l10n/source_strings.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/models/user.dart';
import 'package:mconnect/platform/qq/qq_endpoints.dart';
import 'package:mconnect/video_app/custom_source/custom_source_models.dart';
import 'package:mconnect/video_app/data/video_auth_notifier.dart';
import 'package:mconnect/video_app/data/video_qq_playback_api.dart';
import 'package:mconnect/video_app/data/video_session_http.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';
import 'package:mconnect/video_app/multi_source/quick_source_transport.dart';
import 'package:mconnect/video_app/multi_source/source_coordinator.dart';
import 'package:mconnect/video_app/multi_source/source_service.dart';
import 'package:mconnect/video_app/playback/video_platforms.dart';

const _firstId = 'entry-one';
const _secondId = 'entry-two';
const _completeCookie =
    'qqmusic_uin=42; qm_keyst=entry-fixture; qqmusic_encrypt_uin=entry-fixture';

class _NoScripts extends Fake implements LxSourceEngine {}

class _MemorySessionStorage extends SessionStorage {
  String? cookie;
  User? user;
  int cookieReads = 0;
  int userReads = 0;
  int writes = 0;
  int deletes = 0;

  @override
  Future<String?> loadCookie(PlatformType platform) async {
    cookieReads++;
    return cookie;
  }

  @override
  Future<User?> loadUser(PlatformType platform) async {
    userReads++;
    return user;
  }

  @override
  Future<void> saveCookie(PlatformType platform, String value) async {
    writes++;
    cookie = value;
  }

  @override
  Future<void> saveUser(PlatformType platform, User value) async {
    writes++;
    user = value;
  }

  @override
  Future<void> deleteCookie(PlatformType platform) async {
    deletes++;
    cookie = null;
  }

  @override
  Future<void> deleteUser(PlatformType platform) async {
    deletes++;
    user = null;
  }

  @override
  Future<void> clearAll() async {
    deletes++;
    cookie = null;
    user = null;
  }
}

class _SongReply {
  _SongReply(this.mid, this.numericId);

  final String mid;
  final int numericId;
  String? detailMid;
  int? pay = 0;
  int detailCode = 0;
  int detailStatus = 200;
  int streamCode = 0;
  int streamStatus = 200;
  List<String> streamBases = [];
  Completer<void>? detailBarrier;
  Completer<void>? streamBarrier;
  final detailStarted = Completer<void>();
  final streamStarted = Completer<void>();
}

class _Adapter implements HttpClientAdapter {
  _Adapter(this.respond);

  final Future<ResponseBody> Function(RequestOptions) respond;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => respond(options);

  @override
  void close({bool force = false}) {}
}

class _EntryFixture {
  _EntryFixture() {
    dio = createPlatformDio(
      platform: PlatformType.qq,
      headers: {
        'User-Agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
        'Referer': 'https://y.qq.com/',
        'Origin': 'https://y.qq.com',
      },
      onSessionExpired: legacyNotices.add,
    )..httpClientAdapter = _Adapter(_respond);
    api = IkPublicStandardQqApi(dio: dio);
    platform = VideoQqPlatform(
      api: api,
      onResolved: (info) {
        final key = '${info.platform.name}:${info.songId}';
        final evidence =
            Zone.current[evidenceKey] as Map<String, VideoStreamInfo>?;
        evidence?[key] = info;
        streamInfos[key] = info;
      },
    );
    auth = VideoAuthNotifier(
      platformResolver: (_) => platform,
      sessionStorage: storage,
      platforms: const [PlatformType.qq],
    );
    attachVideoSessionGuard(dio, PlatformType.qq, auth);
    QuickSourceTransport.install(dio);
    dio.interceptors.add(
      InterceptorsWrapper(
        onResponse: (response, handler) {
          responses.add(response);
          responseEvidence.add(Zone.current[evidenceKey]);
          handler.next(response);
        },
        onError: (error, handler) {
          errors.add(error);
          handler.next(error);
        },
      ),
    );
    service = MultiSourceService(
      platformResolver: (_) => platform,
      engine: _NoScripts(),
      officialResolve: (song, candidate, token) {
        Future<String> request() =>
            platform.getSongUrl(song.id, quality: candidate.quality);
        if (balancedSupported &&
            candidate.quality == AudioLevel.low &&
            Zone.current[evidenceKey] != null) {
          return api.withPublicStandardPlayback(token, request);
        }
        return api.withCancellation(token, request);
      },
      streamInfo: (song) =>
          ((Zone.current[evidenceKey] as Map<String, VideoStreamInfo>?) ??
          streamInfos)['${song.platform.name}:${song.id}'],
    );
  }

  final storage = _MemorySessionStorage();
  final evidenceKey = Object();
  final streamInfos = <String, VideoStreamInfo>{};
  final evidenceByToken = <CancelToken, Map<String, VideoStreamInfo>>{};
  final tokens = <CancelToken>{};
  final requests = <RequestOptions>[];
  final qrRequests = <RequestOptions>[];
  final qrStarted = Completer<void>();
  Completer<void>? qrBarrier;
  final responses = <Response<dynamic>>[];
  final errors = <DioException>[];
  final requestEvidence = <Object?>[];
  final responseEvidence = <Object?>[];
  final legacyNotices = <PlatformType>[];
  final replies = {
    _firstId: _SongReply(_firstId, 1),
    _secondId: _SongReply(_secondId, 2),
  };
  late final Dio dio;
  late final IkPublicStandardQqApi api;
  late final VideoQqPlatform platform;
  late final VideoAuthNotifier auth;
  late final MultiSourceService service;
  bool balancedSupported = true;

  List<RequestOptions> get streamRequests =>
      requests.where((request) => _body(request).containsKey('req_1')).toList();

  Future<ResolvedSource> resolve({
    String id = _firstId,
    AudioLevel quality = AudioLevel.low,
    bool smartBalanced = true,
    bool download = false,
    CancelToken? token,
    Set<String>? failedHosts,
  }) {
    final requestToken = token ?? CancelToken();
    tokens.add(requestToken);
    final song = Song(
      id: id,
      name: '正式入口离线夹具',
      platform: PlatformType.qq,
      artists: const [],
    );
    final candidate = SourceCandidate(
      id: 'official',
      name: 'QQ',
      quality: quality,
      official: true,
    );
    if (download) {
      return service.resolve(
        song,
        candidate,
        requestToken,
        purpose: CustomSourcePurpose.download,
      );
    }
    Future<ResolvedSource> request() {
      if (!smartBalanced || !candidate.official) {
        return service.resolve(song, candidate, requestToken);
      }
      final evidence = <String, VideoStreamInfo>{};
      evidenceByToken[requestToken] = evidence;
      return runZoned(
        () => service.resolve(song, candidate, requestToken),
        zoneValues: {evidenceKey: evidence},
      );
    }

    return QuickSourceTransport.run(
      requestToken,
      request,
      failedHosts: failedHosts ?? <String>{},
      timeout: const Duration(seconds: 5),
    );
  }

  Future<ResponseBody> _respond(RequestOptions options) async {
    if (options.path == QqEndpoints.qrShow) {
      qrRequests.add(options);
      if (!qrStarted.isCompleted) qrStarted.complete();
      await qrBarrier?.future;
      return ResponseBody.fromBytes(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/l9sAAAAASUVORK5CYII=',
        ),
        200,
        headers: {
          Headers.contentTypeHeader: ['image/png'],
          'set-cookie': ['qrsig=qr-fixture; Path=/; HttpOnly'],
        },
      );
    }
    requests.add(options);
    requestEvidence.add(Zone.current[evidenceKey]);
    final body = _body(options);
    final isStream = body.containsKey('req_1');
    final module = body[isStream ? 'req_1' : 'req_0'] as Map;
    final param = module['param'] as Map;
    final id = isStream
        ? (param['songmid'] as List).single as String
        : '${param['song_mid'] ?? param['song_id']}';
    final reply =
        replies[id] ??
        replies.values.singleWhere((value) => '${value.numericId}' == id);
    if (!isStream) {
      if (!reply.detailStarted.isCompleted) reply.detailStarted.complete();
      await reply.detailBarrier?.future;
      return _json({
        'code': 0,
        'req_0': {
          'code': reply.detailCode,
          'data': {
            'track_info': {
              'id': reply.numericId,
              'mid': reply.detailMid ?? reply.mid,
              'type': 0,
              'file': {'media_mid': 'media_${reply.mid}'},
              if (reply.pay != null) 'pay': {'pay_play': reply.pay},
              'unrelated': {'code': 401, 'pay_play': 1},
            },
          },
        },
      }, status: reply.detailStatus);
    }
    if (!reply.streamStarted.isCompleted) reply.streamStarted.complete();
    await reply.streamBarrier?.future;
    final filename = (param['filename'] as List).single;
    return _json({
      'code': 0,
      if (body.containsKey('req_0'))
        'req_0': {
          'code': 0,
          'data': {
            'sip': ['http://entry.qqmusic.qq.com/'],
          },
        },
      'req_1': {
        'code': reply.streamCode,
        'data': {
          'sip': reply.streamBases,
          'midurlinfo': [
            {
              'result': 0,
              'songmid': id,
              'purl': '$filename?opaque=entry%2Bfixture',
              'br': 128000,
            },
          ],
        },
      },
    }, status: reply.streamStatus);
  }

  void close() {
    for (final token in tokens) {
      token.cancel();
    }
    final pendingQr = qrBarrier;
    if (pendingQr != null && !pendingQr.isCompleted) pendingQr.complete();
    for (final reply in replies.values) {
      for (final barrier in [reply.detailBarrier, reply.streamBarrier]) {
        if (barrier != null && !barrier.isCompleted) barrier.complete();
      }
    }
    dio.close(force: true);
    auth.dispose();
  }
}

Map<String, dynamic> _body(RequestOptions options) =>
    options.data as Map<String, dynamic>;

ResponseBody _json(Object body, {int status = 200}) => ResponseBody.fromString(
  jsonEncode(body),
  status,
  headers: {
    Headers.contentTypeHeader: [Headers.jsonContentType],
  },
);

_EntryFixture _fixture() {
  final fixture = _EntryFixture();
  addTearDown(fixture.close);
  return fixture;
}

Matcher get _invalidUrl => isA<SourceFailure>()
    .having((failure) => failure.code, '错误分类', 'url')
    .having((failure) => failure.message, '界面文案', SourceStrings.invalidUrl);

Matcher get _cancelled => predicate<Object>(
  (error) => sourceFailure(error).code == 'requestCancelled',
  '保持取消分类，不变成网络或无效地址错误',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('Q01 正式HTTP装配的纯匿名标准档穿过双层作用域并交付HTTPS', () async {
    final fixture = _fixture();
    await fixture.auth.init();
    final token = CancelToken();
    final resolved = await fixture.resolve(token: token);

    expect(
      resolved.url.toString(),
      'https://entry.qqmusic.qq.com/M500media_entry-one.mp3'
      '?opaque=entry%2Bfixture',
    );
    expect(resolved.format, 'mp3');
    expect(resolved.bitrate, 128000);
    expect(fixture.requests, hasLength(2));
    expect(fixture.responses, hasLength(2));
    expect(fixture.storage.cookieReads, 1);
    expect(fixture.storage.userReads, 1);
    expect(fixture.storage.writes + fixture.storage.deletes, 0);
    expect(fixture.auth.state.userFor(PlatformType.qq), isNull);
    expect(fixture.api.cookie, isNull);
    expect(fixture.legacyNotices, isEmpty);
    expect(
      fixture.dio.interceptors.whereType<PlatformErrorInterceptor>(),
      hasLength(1),
    );
    expect(
      fixture.dio.interceptors.whereType<IdempotentRetryGuard>(),
      hasLength(1),
    );
    final evidence = fixture.evidenceByToken[token]!;
    expect(evidence.keys, ['qq:$_firstId']);
    expect(fixture.requestEvidence, everyElement(same(evidence)));
    expect(fixture.responseEvidence, everyElement(same(evidence)));
    for (final request in fixture.requests) {
      expect(request.method, 'POST');
      expect(request.cancelToken, same(token));
      expect(request.extra['video.sessionEpoch.qq'], 0);
      expect(request.extra['ik.quickSourceScope'], isNotNull);
      expect(request.headers['Referer'], 'https://y.qq.com/');
      expect(request.headers['Origin'], 'https://y.qq.com');
      expect(request.headers['cookie'], isNull);
      for (final timeout in [
        request.connectTimeout,
        request.sendTimeout,
        request.receiveTimeout,
      ]) {
        expect(timeout, isNotNull);
        expect(timeout!.inMicroseconds, greaterThan(0));
        expect(timeout.inMicroseconds, lessThanOrEqualTo(5000000));
      }
    }
    final batch = _body(fixture.streamRequests.single);
    expect(batch['req_0']['method'], 'GetCdnDispatch');
    expect(batch['req_0']['param']['guid'], batch['req_1']['param']['guid']);
    final detail = fixture.responses.first.data['req_0']['data']['track_info'];
    expect(detail['pay'], {'pay_play': 0});
    expect(detail['unrelated'], {'code': 401, 'pay_play': 1});
    expect(fixture.errors, isEmpty);
  });

  test('Q01 热曲仍重新核实免费资格，旧缓存不省略本次详情', () async {
    final fixture = _fixture();
    await fixture.resolve();
    await fixture.resolve();
    expect(fixture.requests, hasLength(4));
    expect(fixture.streamRequests, hasLength(2));
    expect(
      fixture.streamRequests.map(
        (request) => _body(request)['req_0']['method'],
      ),
      everyElement('GetCdnDispatch'),
    );
  });

  test('Q02 真实恢复不完整合成会话后UI未登录但Cookie仍阻止匿名调度', () async {
    final fixture = _fixture();
    fixture.storage.cookie = 'uin=42';
    fixture.storage.user = const User(
      id: '42',
      nickname: '离线合成用户',
      platform: PlatformType.qq,
    );
    await fixture.auth.init();

    expect(fixture.requests, isEmpty);
    expect(fixture.auth.state.userFor(PlatformType.qq), isNull);
    expect(await fixture.platform.getUserInfo(), isNull);
    expect(fixture.api.hasCompleteMusicSession, isFalse);
    expect(fixture.api.cookie, 'uin=42');
    await expectLater(fixture.resolve(), throwsA(_invalidUrl));
    expect(_body(fixture.streamRequests.single).containsKey('req_0'), isFalse);
    expect(_body(fixture.streamRequests.single)['comm']['uin'], '42');
    expect(fixture.dio.options.headers['cookie'], 'uin=42');
    expect(fixture.storage.cookie, 'uin=42');
    expect(fixture.storage.cookieReads, 1);
    expect(fixture.storage.userReads, 1);
    expect(fixture.storage.writes + fixture.storage.deletes, 0);
    expect(fixture.auth.state.expiryNoticeId, 0);
  });

  test('Q02 真实二维码API写入合成qrsig后未登录的同曲从成功变为无效地址', () async {
    final fixture = _fixture();
    await fixture.auth.init();
    final resolved = await fixture.resolve();
    expect(resolved.url.scheme, 'https');
    expect(_body(fixture.streamRequests.single).containsKey('req_0'), isTrue);
    expect(fixture.api.cookie, isNull);

    expect(await fixture.api.getQrImage(), isNotEmpty);
    expect(fixture.qrRequests, hasLength(1));
    expect(fixture.qrRequests.single.method, 'GET');
    expect(fixture.qrRequests.single.responseType, ResponseType.bytes);
    expect(fixture.qrRequests.single.extra['video.sessionEpoch.qq'], 0);
    expect(fixture.qrRequests.single.extra['ik.quickSourceScope'], isNull);
    expect(fixture.auth.state.userFor(PlatformType.qq), isNull);
    expect(await fixture.platform.getUserInfo(), isNull);
    expect(fixture.api.hasCompleteMusicSession, isFalse);
    expect(fixture.api.cookie, 'qrsig=qr-fixture');
    expect(fixture.dio.options.headers['cookie'], 'qrsig=qr-fixture');

    await expectLater(fixture.resolve(), throwsA(_invalidUrl));
    expect(fixture.streamRequests, hasLength(2));
    expect(_body(fixture.streamRequests.last).containsKey('req_0'), isFalse);
    expect(fixture.streamRequests.last.headers['cookie'], 'qrsig=qr-fixture');
    expect(fixture.storage.cookie, isNull);
    expect(fixture.storage.writes + fixture.storage.deletes, 0);
    expect(fixture.auth.state.expiryNoticeId, 0);
  });

  test('Q02 未取消的二维码API迟到响应仍写合成qrsig并使同曲失效，不覆盖UI销毁', () async {
    final fixture = _fixture();
    await fixture.auth.init();
    final barrier = Completer<void>();
    fixture.qrBarrier = barrier;
    final pendingImage = fixture.api.getQrImage();
    await fixture.qrStarted.future;

    expect(fixture.api.cookie, isNull);
    expect(fixture.dio.options.headers['cookie'], isNull);
    expect(fixture.auth.state.userFor(PlatformType.qq), isNull);
    final resolved = await fixture.resolve();
    expect(resolved.url.scheme, 'https');
    expect(_body(fixture.streamRequests.single).containsKey('req_0'), isTrue);
    expect(fixture.api.cookie, isNull);

    barrier.complete();
    expect(await pendingImage, isNotEmpty);
    expect(fixture.auth.state.userFor(PlatformType.qq), isNull);
    expect(await fixture.platform.getUserInfo(), isNull);
    expect(fixture.api.hasCompleteMusicSession, isFalse);
    expect(fixture.api.cookie, 'qrsig=qr-fixture');
    expect(fixture.dio.options.headers['cookie'], 'qrsig=qr-fixture');
    await expectLater(fixture.resolve(), throwsA(_invalidUrl));
    expect(fixture.qrRequests, hasLength(1));
    expect(fixture.streamRequests, hasLength(2));
    expect(_body(fixture.streamRequests.last).containsKey('req_0'), isFalse);
    expect(fixture.streamRequests.last.headers['cookie'], 'qrsig=qr-fixture');
    expect(fixture.storage.cookie, isNull);
    expect(fixture.storage.writes + fixture.storage.deletes, 0);
    expect(fixture.auth.state.expiryNoticeId, 0);
  });

  for (final status in [401, 503]) {
    test('Q03 详情HTTP$status被旧适配器吞掉后仍走旧取流并报无效地址', () async {
      final fixture = _fixture();
      fixture.replies[_firstId]!.detailStatus = status;
      await expectLater(fixture.resolve(), throwsA(_invalidUrl));
      expect(fixture.requests, hasLength(2));
      expect(
        _body(fixture.streamRequests.single).containsKey('req_0'),
        isFalse,
      );
      expect(fixture.auth.state.expiryNoticeId, 0);
      expect(fixture.legacyNotices, isEmpty);
      expect(fixture.storage.writes + fixture.storage.deletes, 0);
      if (status == 401) {
        expect(fixture.errors.single.error, isA<LoginExpiredException>());
      } else {
        expect(fixture.errors, isEmpty);
      }
    });
  }

  for (final missing in ['缺少pay', '曲目不符', '详情业务失败', '改为付费']) {
    test('Q03 已成功曲目本次$missing不借旧免费资格', () async {
      final fixture = _fixture();
      await fixture.resolve();
      final reply = fixture.replies[_firstId]!;
      switch (missing) {
        case '缺少pay':
          reply.pay = null;
        case '曲目不符':
          reply.detailMid = 'different-mid';
        case '详情业务失败':
          reply.detailCode = 1;
        case '改为付费':
          reply.pay = 1;
      }
      await expectLater(fixture.resolve(), throwsA(_invalidUrl));
      expect(fixture.requests, hasLength(4));
      expect(_body(fixture.streamRequests.first).containsKey('req_0'), isTrue);
      expect(_body(fixture.streamRequests.last).containsKey('req_0'), isFalse);
      expect(_body(fixture.streamRequests.last)['req_1']['param']['songmid'], [
        _firstId,
      ]);
    });
  }

  test('Q03 HTTP200业务1000由QQ适配器分类，HTTP守卫不递归扫描业务码', () async {
    final fixture = _fixture();
    fixture.replies[_firstId]!.streamCode = 1000;
    await expectLater(fixture.resolve(), throwsA(isA<LoginExpiredException>()));
    expect(fixture.responses, hasLength(2));
    expect(fixture.responses.last.data['req_1']['code'], 1000);
    expect(fixture.errors, isEmpty);
    expect(fixture.auth.state.expiryNoticeId, 0);
    expect(fixture.legacyNotices, isEmpty);
  });

  test('Q03 取流HTTP401经真实错误翻译和守卫保留登录失效类型', () async {
    final fixture = _fixture();
    fixture.replies[_firstId]!.streamStatus = 401;
    await expectLater(fixture.resolve(), throwsA(isA<LoginExpiredException>()));
    expect(fixture.requests, hasLength(2));
    expect(fixture.errors.single.error, isA<LoginExpiredException>());
    expect(fixture.errors.single.response?.statusCode, 401);
    expect(fixture.auth.state.expiryNoticeId, 0);
    expect(fixture.legacyNotices, isEmpty);
  });

  test('Q03 取流HTTP503由快速传输归类且POST不重试', () async {
    final fixture = _fixture();
    fixture.replies[_firstId]!.streamStatus = 503;
    await expectLater(
      fixture.resolve(),
      throwsA(
        isA<SourceFailure>().having(
          (failure) => failure.code,
          '错误分类',
          'serverError',
        ),
      ),
    );
    expect(fixture.requests, hasLength(2));
    expect(fixture.errors, isEmpty);
    expect(fixture.streamInfos, isEmpty);
  });

  test('Q04 未启用智能均衡时不建立公开标准作用域', () async {
    final fixture = _fixture();
    await expectLater(
      fixture.resolve(smartBalanced: false),
      throwsA(_invalidUrl),
    );
    expect(_body(fixture.streamRequests.single).containsKey('req_0'), isFalse);
    expect(fixture.requestEvidence, everyElement(isNull));
    expect(fixture.evidenceByToken, isEmpty);
  });

  test('Q04 不支持智能均衡的平台保留旧官方取流路径', () async {
    final fixture = _fixture()..balancedSupported = false;
    await expectLater(fixture.resolve(), throwsA(_invalidUrl));
    expect(_body(fixture.streamRequests.single).containsKey('req_0'), isFalse);
    expect(fixture.requestEvidence, everyElement(isNotNull));
  });

  for (final quality in AudioLevel.values.where(
    (quality) => quality != AudioLevel.low,
  )) {
    test('Q04 非标准档${quality.name}不启用公开标准CDN修复', () async {
      final fixture = _fixture();
      await expectLater(
        fixture.resolve(quality: quality),
        throwsA(_invalidUrl),
      );
      expect(
        _body(fixture.streamRequests.single).containsKey('req_0'),
        isFalse,
      );
    });
  }

  for (final header in ['Cookie', 'Authorization']) {
    test('Q04 既有$header不被删除且不启用匿名修复', () async {
      final fixture = _fixture();
      fixture.dio.options.headers[header] = 'entry-fixture';
      await expectLater(fixture.resolve(), throwsA(_invalidUrl));
      expect(
        _body(fixture.streamRequests.single).containsKey('req_0'),
        isFalse,
      );
      expect(fixture.dio.options.headers[header], 'entry-fixture');
    });
  }

  test('Q04 完整合成会话沿用原sip而不走匿名调度', () async {
    final fixture = _fixture();
    fixture.api.restoreCookie(_completeCookie);
    fixture.replies[_firstId]!.streamBases = [
      'https://existing.qqmusic.qq.com/',
    ];
    final resolved = await fixture.resolve();
    expect(fixture.api.hasCompleteMusicSession, isTrue);
    expect(fixture.api.cookie, _completeCookie);
    expect(resolved.url.host, 'existing.qqmusic.qq.com');
    expect(_body(fixture.streamRequests.single).containsKey('req_0'), isFalse);
    expect(
      _body(fixture.streamRequests.single)['comm']['authst'],
      'entry-fixture',
    );
  });

  test('Q04 下载不进入播放作用域，原sip仍可使用', () async {
    final fixture = _fixture();
    await expectLater(fixture.resolve(download: true), throwsA(_invalidUrl));
    fixture.replies[_firstId]!.streamBases = [
      'https://download.qqmusic.qq.com/',
    ];
    final resolved = await fixture.resolve(download: true);
    expect(resolved.url.host, 'download.qqmusic.qq.com');
    expect(fixture.requests, hasLength(3));
    expect(fixture.requestEvidence, everyElement(isNull));
    expect(
      fixture.requests.map((request) => request.extra['ik.quickSourceScope']),
      everyElement(isNull),
    );
    expect(
      fixture.streamRequests.map(
        (request) => _body(request).containsKey('req_0'),
      ),
      everyElement(isFalse),
    );
  });

  test('Q05 已取消请求不发详情或取流', () async {
    final fixture = _fixture();
    final token = CancelToken()..cancel();
    await expectLater(fixture.resolve(token: token), throwsA(_cancelled));
    expect(fixture.requests, isEmpty);
    expect(fixture.streamInfos, isEmpty);
  });

  for (final phase in ['详情', '取流']) {
    test('Q05 $phase中途取消，迟到响应不能回填播放证据', () async {
      final fixture = _fixture();
      final reply = fixture.replies[_firstId]!;
      final barrier = Completer<void>();
      if (phase == '详情') {
        reply.detailBarrier = barrier;
      } else {
        reply.streamBarrier = barrier;
      }
      final token = CancelToken();
      final result = expectLater(
        fixture.resolve(token: token),
        throwsA(_cancelled),
      );
      await (phase == '详情' ? reply.detailStarted : reply.streamStarted).future;
      token.cancel();
      barrier.complete();
      await result;
      expect(fixture.requests, hasLength(phase == '详情' ? 1 : 2));
      expect(fixture.streamInfos, isEmpty);
      expect(fixture.evidenceByToken[token], isEmpty);
    });
  }

  test('Q05 并发曲目的免费资格和来源证据不交叉', () async {
    final fixture = _fixture();
    final firstReply = fixture.replies[_firstId]!;
    final firstBarrier = Completer<void>();
    firstReply.detailBarrier = firstBarrier;
    fixture.replies[_secondId]!.pay = 1;
    final firstToken = CancelToken();
    final secondToken = CancelToken();
    final first = fixture.resolve(token: firstToken);
    await firstReply.detailStarted.future;
    await expectLater(
      fixture.resolve(id: _secondId, token: secondToken),
      throwsA(_invalidUrl),
    );
    firstBarrier.complete();
    final resolved = await first;
    expect(resolved.url.path, '/M500media_entry-one.mp3');
    expect(fixture.requests, hasLength(4));
    expect(fixture.streamRequests, hasLength(2));
    for (final request in fixture.streamRequests) {
      final body = _body(request);
      final mid = (body['req_1']['param']['songmid'] as List).single;
      expect(body.containsKey('req_0'), mid == _firstId);
      expect(
        request.cancelToken,
        same(mid == _firstId ? firstToken : secondToken),
      );
    }
    expect(fixture.evidenceByToken[firstToken]!.keys, ['qq:$_firstId']);
    expect(fixture.evidenceByToken[secondToken]!.keys, ['qq:$_secondId']);
    expect(
      identical(
        fixture.evidenceByToken[firstToken],
        fixture.evidenceByToken[secondToken],
      ),
      isFalse,
    );
  });

  test('Q05 取消一个并发请求不取消另一个曲目', () async {
    final fixture = _fixture();
    final reply = fixture.replies[_firstId]!;
    final barrier = Completer<void>();
    reply.detailBarrier = barrier;
    final firstToken = CancelToken();
    final secondToken = CancelToken();
    final cancelled = expectLater(
      fixture.resolve(token: firstToken),
      throwsA(_cancelled),
    );
    await reply.detailStarted.future;
    final resolved = await fixture.resolve(id: _secondId, token: secondToken);
    firstToken.cancel();
    barrier.complete();
    await cancelled;
    expect(resolved.url.path, '/M500media_entry-two.mp3');
    expect(secondToken.isCancelled, isFalse);
    expect(fixture.streamRequests, hasLength(1));
    expect(fixture.evidenceByToken[firstToken], isEmpty);
    expect(fixture.evidenceByToken[secondToken]!.keys, ['qq:$_secondId']);
    expect(fixture.streamInfos.keys, ['qq:$_secondId']);
  });

  test('Q05 共享不可达主机证据阻止重复HTTP，不误报原生加载问题', () async {
    final fixture = _fixture();
    final failedHosts = {Uri.parse(QqEndpoints.musicu).host};
    await expectLater(
      fixture.resolve(failedHosts: failedHosts),
      throwsA(
        isA<SourceFailure>()
            .having((failure) => failure.code, '错误分类', 'network')
            .having((failure) => failure.sourceWide, '源级失败', isTrue),
      ),
    );
    expect(fixture.requests, isEmpty);
    expect(fixture.streamInfos, isEmpty);
  });
}
