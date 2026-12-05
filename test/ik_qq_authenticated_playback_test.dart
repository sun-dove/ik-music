import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/core/network/platform_http.dart';
import 'package:mconnect/l10n/source_strings.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/platform/qq/qq_endpoints.dart';
import 'package:mconnect/video_app/custom_source/custom_source_models.dart';
import 'package:mconnect/video_app/data/ik_qq_authenticated_playback_api.dart';
import 'package:mconnect/video_app/data/ik_qq_guest_standard_recovery.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';
import 'package:mconnect/video_app/multi_source/quick_source_transport.dart';
import 'package:mconnect/video_app/multi_source/source_coordinator.dart';
import 'package:mconnect/video_app/multi_source/source_service.dart';
import 'package:mconnect/video_app/playback/video_platforms.dart';

const _firstId = 'account-one';
const _secondId = 'account-two';
const _cookie =
    'qqmusic_uin=42; qm_keyst=offline-account-key; '
    'qqmusic_encrypt_uin=offline-encrypted-account';
const _signature = 'fixture+/=';
const _query = 'vkey=fixture%2B%2F%3D&opaque=a%2Bb%2Fc%3D&opaque=two';

class _NoScripts extends Fake implements LxSourceEngine {}

class _Adapter implements HttpClientAdapter {
  _Adapter(this.reply);

  final Future<ResponseBody> Function(RequestOptions) reply;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => reply(options);

  @override
  void close({bool force = false}) {}
}

class _Reply {
  _Reply(this.mid, this.numericId);

  final String mid;
  final int numericId;
  int? pay = 1;
  int detailStatus = 200;
  Object? outerCode = 0, streamCode = 0, itemCode = 0;
  int streamStatus = 200;
  Object? dispatchOuterCode = 0, dispatchCode = 0;
  int dispatchStatus = 200;
  DioExceptionType? dispatchError;
  String? purl, returnedMid;
  bool includeMid = true;
  bool includeEntrySignature = true;
  Object? entrySignature = _signature;
  Object? trial;
  int itemCount = 1;
  Object? streamBases = <String>[];
  Object? dispatchBases = ['http://account.qqmusic.qq.com/'];
  bool dispatchModule = true, dispatchData = true;
  bool detailTrack = true;
  int? detailNumericId;
  String? detailMid;
  Duration streamDelay = Duration.zero;
  Completer<void>? detailBarrier, streamBarrier, dispatchBarrier;
  final detailStarted = Completer<void>();
  final streamStarted = Completer<void>();
  final dispatchStarted = Completer<void>();

  String get signed => 'M500media_$mid.mp3?$_query';
}

class _Outcome {
  const _Outcome({this.resolved, this.error});

  final ResolvedSource? resolved;
  final Object? error;
}

class _Fixture {
  _Fixture() {
    dio = createPlatformDio(
      platform: PlatformType.qq,
      onSessionExpired: notices.add,
      headers: {
        'User-Agent': 'offline-account-fixture',
        'Referer': 'https://y.qq.com/',
        'Origin': 'https://y.qq.com',
        'Authorization': 'offline-account-authorization',
        'X-Account-Only': 'preserve-this-client',
      },
    )..httpClientAdapter = _Adapter(_respond);
    QuickSourceTransport.install(dio);
    api = IkQqAuthenticatedPlaybackApi(dio: dio, session: snapshot);
    api.setCookie(_cookie);
    dio.interceptors.add(
      InterceptorsWrapper(
        onResponse: (response, handler) {
          responses.add(response);
          handler.next(response);
        },
      ),
    );
    platform = VideoQqPlatform(
      api: api,
      onResolved: (info) {
        localInfo[info.songId] = info;
        api.publishAuthenticatedResolution(() {
          evidence.add(info);
          evidenceZones.add(Zone.current[zoneKey]);
        });
      },
    );
    service = MultiSourceService(
      platformResolver: (_) => platform,
      engine: _NoScripts(),
      officialResolve: (song, candidate, token) {
        Future<String> request() =>
            platform.getSongUrl(song.id, quality: candidate.quality);
        return publicScope
            ? api.withPublicStandardPlayback(token, request)
            : api.withCancellation(token, request);
      },
      streamInfo: (song) => localInfo[song.id],
    );
  }

  final replies = {
    _firstId: _Reply(_firstId, 11),
    _secondId: _Reply(_secondId, 22),
  };
  final requests = <RequestOptions>[];
  final requestBodies = <Map<String, dynamic>>[];
  final responses = <Response<dynamic>>[];
  final notices = <PlatformType>[];
  final evidence = <VideoStreamInfo>[];
  final localInfo = <String, VideoStreamInfo>{};
  final tokens = <CancelToken>{};
  final failedHosts = <String>{};
  final replyByToken = <CancelToken, _Reply>{};
  final zoneKey = Object();
  final sentinel = Object();
  final requestZones = <Object?>[];
  final evidenceZones = <Object?>[];
  final resultStarted = Completer<void>();
  Completer<void>? resultBarrier;
  late final Dio dio;
  late final IkQqAuthenticatedPlaybackApi api;
  late final VideoQqPlatform platform;
  late final MultiSourceService service;
  bool authenticated = true, complete = true, busy = false;
  bool publicScope = true;
  int epoch = 4, revision = 9;
  void Function(RequestOptions)? beforeStreamReply;

  IkQqGuestSession snapshot() => IkQqGuestSession(
    authenticated: authenticated,
    complete: complete && api.hasCompleteMusicSession,
    busy: busy,
    epoch: epoch,
    revision: revision + api.personalDailySessionChanges.value,
  );

  List<RequestOptions> get streams =>
      requests.where((request) => _body(request).containsKey('req_1')).toList();

  List<RequestOptions> get dispatches => requests.where((request) {
    final module = _body(request)['req_0'];
    return module is Map && module['method'] == 'GetCdnDispatch';
  }).toList();

  List<RequestOptions> get details => requests.where((request) {
    final module = _body(request)['req_0'];
    return module is Map && module['method'] == 'get_song_detail_yqq';
  }).toList();

  Future<ResolvedSource> resolve({
    String id = _firstId,
    PlatformType songPlatform = PlatformType.qq,
    AudioLevel quality = AudioLevel.low,
    bool official = true,
    bool windows = true,
    bool smartBalanced = true,
    bool defaults = false,
    bool enabled = true,
    CustomSourcePurpose purpose = CustomSourcePurpose.play,
    CancelToken? token,
    Duration timeout = const Duration(seconds: 3),
  }) {
    final activeToken = token ?? CancelToken();
    tokens.add(activeToken);
    final song = Song(
      id: id,
      name: '同账户标准档离线门',
      platform: songPlatform,
      artists: const [],
    );
    final candidate = SourceCandidate(
      id: official ? 'official' : 'custom',
      name: 'QQ',
      quality: quality,
      official: official,
    );
    Future<ResolvedSource> request() async {
      final resolved = await service.resolve(
        song,
        official ? candidate : _candidate(quality: quality),
        activeToken,
        purpose: purpose,
      );
      if (!resultStarted.isCompleted) resultStarted.complete();
      await resultBarrier?.future;
      return resolved;
    }

    return QuickSourceTransport.run(
      activeToken,
      () {
        if (!enabled) return request();
        if (defaults) {
          return api.withAuthenticatedStandardPlayback(
            song,
            candidate,
            activeToken,
            request,
          );
        }
        return api.withAuthenticatedStandardPlayback(
          song,
          candidate,
          activeToken,
          request,
          windows: windows,
          smartBalanced: smartBalanced,
          purpose: purpose,
        );
      },
      failedHosts: failedHosts,
      timeout: timeout,
    );
  }

  Future<ResponseBody> _respond(RequestOptions options) async {
    requests.add(options);
    requestZones.add(Zone.current[zoneKey]);
    final body = _body(options);
    requestBodies.add(
      Map<String, dynamic>.from(jsonDecode(jsonEncode(body)) as Map),
    );
    final stream = body['req_1'];
    final other = body['req_0'];
    if (stream is Map) {
      final param = stream['param'] as Map;
      final mid = (param['songmid'] as List).first as String;
      final reply = replies[mid] ?? replies[_firstId]!;
      replyByToken[options.cancelToken!] = reply;
      if (!reply.streamStarted.isCompleted) reply.streamStarted.complete();
      await reply.streamBarrier?.future;
      if (reply.streamDelay > Duration.zero) {
        await Future<void>.delayed(reply.streamDelay);
      }
      beforeStreamReply?.call(options);
      final filename = (param['filename'] as List).first;
      return _json({
        if (reply.outerCode != null) 'code': reply.outerCode,
        'req_1': {
          if (reply.streamCode != null) 'code': reply.streamCode,
          'data': {
            'sip': reply.streamBases,
            'midurlinfo': List.generate(
              reply.itemCount,
              (_) => {
                if (reply.itemCode != null) 'result': reply.itemCode,
                if (reply.includeMid) 'songmid': reply.returnedMid ?? mid,
                'filename': filename,
                'purl': reply.purl ?? '$filename?$_query',
                if (reply.includeEntrySignature) 'vkey': reply.entrySignature,
                'freeTrialInfo': reply.trial,
                'br': 128000,
              },
            ),
          },
        },
      }, status: reply.streamStatus);
    }
    if (other is Map && other['method'] == 'GetCdnDispatch') {
      final reply = replyByToken[options.cancelToken] ?? replies[_firstId]!;
      if (!reply.dispatchStarted.isCompleted) reply.dispatchStarted.complete();
      await reply.dispatchBarrier?.future;
      final transport = reply.dispatchError;
      if (transport != null) {
        throw DioException(requestOptions: options, type: transport);
      }
      return _json({
        if (reply.dispatchOuterCode != null) 'code': reply.dispatchOuterCode,
        if (reply.dispatchModule)
          'req_0': {
            if (reply.dispatchCode != null) 'code': reply.dispatchCode,
            if (reply.dispatchData) 'data': {'sip': reply.dispatchBases},
          },
      }, status: reply.dispatchStatus);
    }
    final param = (other as Map)['param'] as Map;
    final id = '${param['song_mid'] ?? param['song_id']}';
    final reply =
        replies[id] ??
        replies.values.singleWhere((value) => '${value.numericId}' == id);
    if (!reply.detailStarted.isCompleted) reply.detailStarted.complete();
    await reply.detailBarrier?.future;
    return _json({
      'code': 0,
      'req_0': {
        'code': 0,
        'data': {
          if (reply.detailTrack)
            'track_info': {
              'id': reply.detailNumericId ?? reply.numericId,
              'mid': reply.detailMid ?? reply.mid,
              'type': 0,
              'file': {'media_mid': 'media_${reply.mid}'},
              if (reply.pay != null) 'pay': {'pay_play': reply.pay},
            },
        },
      },
    }, status: reply.detailStatus);
  }

  void close() {
    for (final token in tokens) {
      token.cancel();
    }
    for (final reply in replies.values) {
      for (final barrier in [
        reply.detailBarrier,
        reply.streamBarrier,
        reply.dispatchBarrier,
      ]) {
        if (barrier != null && !barrier.isCompleted) barrier.complete();
      }
    }
    final barrier = resultBarrier;
    if (barrier != null && !barrier.isCompleted) barrier.complete();
    dio.close(force: true);
  }
}

SourceCandidate _candidate({AudioLevel quality = AudioLevel.low}) =>
    SourceCandidate(
      id: 'official',
      name: 'QQ',
      quality: quality,
      official: true,
    );

const _song = Song(
  id: _firstId,
  name: '同账户标准档离线门',
  platform: PlatformType.qq,
  artists: [],
);

Map<String, dynamic> _body(RequestOptions options) =>
    options.data as Map<String, dynamic>;

ResponseBody _json(Object body, {int status = 200}) => ResponseBody.fromString(
  jsonEncode(body),
  status,
  headers: {
    Headers.contentTypeHeader: [Headers.jsonContentType],
  },
);

_Fixture _fixture() {
  final fixture = _Fixture();
  addTearDown(fixture.close);
  return fixture;
}

Future<_Outcome> _capture(Future<ResolvedSource> future) async {
  try {
    return _Outcome(resolved: await future);
  } on Object catch (error) {
    return _Outcome(error: error);
  }
}

Future<void> _waitPhase(
  Completer<void> started,
  Future<_Outcome> pending,
) async {
  expect(
    await Future.any([
      started.future.then((_) => true),
      pending.then((_) => false),
    ]),
    isTrue,
    reason: '必须到达待验阶段，不能用提前失败冒充取消或会话门通过',
  );
}

void _noRepair(_Fixture fixture, _Outcome outcome) {
  expect(outcome.resolved, isNull);
  expect(outcome.error, isNotNull);
  expect(fixture.dispatches, isEmpty);
}

void _unchangedRequest(_Fixture fixture) {
  expect(fixture.streams, hasLength(1));
  final original = _body(fixture.streams.single);
  expect(original.keys, unorderedEquals(['comm', 'req_1']));
  expect(original['comm'], {
    'ct': 19,
    'cv': 1845,
    'uin': '42',
    'authst': 'offline-account-key',
    'tmeLoginType': 2,
  });
  expect(original['req_1']['module'], 'music.vkey.GetVkey');
  expect(original['req_1']['method'], 'UrlGetVkey');
  expect(original['req_1']['param']['uin'], '42');
  expect(original['req_1']['param']['ctx'], 0);
  final index = fixture.requests.indexOf(fixture.streams.single);
  expect(original, fixture.requestBodies[index]);
  expect(fixture.api.cookie, _cookie);
  expect(fixture.api.hasCompleteMusicSession, isTrue);
}

void main() {
  test('A01 同账户合法缺址只补一次调度，身份及签名查询原样交付HTTPS', () async {
    final fixture = _fixture();
    final token = CancelToken();
    final revision = fixture.api.personalDailySessionChanges.value;
    final resolved = await fixture.resolve(token: token);

    expect(
      resolved.url.toString(),
      'https://account.qqmusic.qq.com/${fixture.replies[_firstId]!.signed}',
    );
    expect(resolved.format, 'mp3');
    expect(resolved.bitrate, 128000);
    expect(fixture.requests, hasLength(3));
    expect(fixture.details, hasLength(1));
    expect(fixture.dispatches, hasLength(1));
    _unchangedRequest(fixture);
    final original = fixture.streams.single;
    final dispatch = fixture.dispatches.single;
    expect(_body(dispatch), {
      'comm': _body(original)['comm'],
      'req_0': {
        'module': 'CDN.SrfCdnDispatchServer',
        'method': 'GetCdnDispatch',
        'param': {
          'guid': _body(original)['req_1']['param']['guid'],
          'calltype': 0,
          'userip': '',
        },
      },
    });
    expect(dispatch.path, original.path);
    Map<String, dynamic> identityHeaders(RequestOptions request) => {
      for (final header in request.headers.entries)
        if (header.key.toLowerCase() != Headers.contentLengthHeader)
          header.key: header.value,
    };
    expect(identityHeaders(dispatch), identityHeaders(original));
    for (final request in [original, dispatch]) {
      final length = request.headers.entries.singleWhere(
        (header) => header.key.toLowerCase() == Headers.contentLengthHeader,
      );
      expect(int.parse('${length.value}'), greaterThan(0));
    }
    expect(dispatch.cancelToken, same(token));
    expect(original.cancelToken, same(token));
    expect(fixture.api.personalDailySessionChanges.value, revision);
    expect(fixture.notices, isEmpty);
    expect(fixture.evidence.single.songId, _firstId);
  });

  for (final pay in [0, 1, null]) {
    test('A02 当次账户已授权且pay_play=$pay不套匿名免费资格门', () async {
      final fixture = _fixture();
      fixture.replies[_firstId]!.pay = pay;
      expect((await fixture.resolve()).url.scheme, 'https');
      expect(fixture.dispatches, hasLength(1));
      _unchangedRequest(fixture);
    });
  }

  test('A02 缺少独立entry.vkey不影响已有唯一query签名', () async {
    final fixture = _fixture();
    fixture.replies[_firstId]!.includeEntrySignature = false;
    expect((await fixture.resolve()).url.scheme, 'https');
    expect(fixture.dispatches, hasLength(1));
  });

  test('A02 字符MID详情失败保持旧回退，当次vkey授权仍可补址', () async {
    final fixture = _fixture();
    fixture.replies[_firstId]!.detailStatus = 503;
    expect((await fixture.resolve()).url.scheme, 'https');
    expect(fixture.streams, hasLength(1));
    expect(fixture.dispatches, hasLength(1));
  });

  test('A02 数字ID绑定可靠metadata后补址，不把ID当MID猜测', () async {
    final fixture = _fixture();
    final resolved = await fixture.resolve(id: '11');
    expect(resolved.url.path, '/M500media_$_firstId.mp3');
    expect(_body(fixture.details.single)['req_0']['param']['song_id'], 11);
    expect(_body(fixture.streams.single)['req_1']['param']['songmid'], [
      _firstId,
    ]);
    expect(fixture.dispatches, hasLength(1));
  });

  for (final missing in ['无详情', '错误数字ID']) {
    test('A02 数字ID$missing不借无关联metadata补址', () async {
      final fixture = _fixture();
      final reply = fixture.replies[_firstId]!;
      if (missing == '无详情') reply.detailTrack = false;
      if (missing == '错误数字ID') reply.detailNumericId = 33;
      _noRepair(fixture, await _capture(fixture.resolve(id: '11')));
    });
  }

  for (final mode in ['绝对HTTPS', '绝对HTTP', '首sipHTTPS', '首sipHTTP', '首sip外域']) {
    test('A03 原$mode已成功则响应同对象、零调度且不新增拒绝', () async {
      final fixture = _fixture();
      final reply = fixture.replies[_firstId]!;
      String expected;
      if (mode.startsWith('绝对')) {
        expected =
            '${mode == '绝对HTTP' ? 'http' : 'https'}://old.example/${reply.signed}';
        reply.purl = expected;
      } else {
        final base = switch (mode) {
          '首sipHTTP' => 'http://old.qqmusic.qq.com/',
          '首sip外域' => 'https://old.example/',
          _ => 'https://old.qqmusic.qq.com/',
        };
        reply.streamBases = [base, 'https://ignored.qqmusic.qq.com/'];
        expected = '$base${reply.signed}';
      }
      reply.outerCode = null;
      reply.itemCode = null;
      reply.includeMid = false;
      reply.includeEntrySignature = false;
      final token = CancelToken();
      fixture.tokens.add(token);
      final result = await fixture.api.withAuthenticatedStandardPlayback(
        _song,
        _candidate(),
        token,
        () => fixture.api.withPublicStandardPlayback(
          token,
          () => fixture.api.getSongUrl(_firstId),
        ),
        windows: true,
        smartBalanced: true,
      );
      final original = fixture.responses.singleWhere(
        (response) => _body(response.requestOptions).containsKey('req_1'),
      );
      expect(result, same(original.data));
      expect((await fixture.resolve()).url.toString(), expected);
      expect(fixture.dispatches, isEmpty);
      expect(fixture.streams, hasLength(2));
    });
  }

  test('A03 只看实际首sip，无效首项不被后续有效项冒充原成功', () async {
    final fixture = _fixture();
    fixture.replies[_firstId]!.streamBases = [
      '',
      'https://unused.qqmusic.qq.com/',
    ];
    expect((await fixture.resolve()).url.host, 'account.qqmusic.qq.com');
    expect(fixture.dispatches, hasLength(1));
  });

  for (final outside in [
    '未启用',
    '默认参数',
    '非Windows',
    '非智能',
    '下载',
    '非QQ',
    '非官方',
    '未认证',
    '不完整',
    '忙碌',
    '真实API无完整会话',
    '匿名',
  ]) {
    test('A04 $outside保持旧缺址错误且不新增调度', () async {
      final fixture = _fixture();
      if (outside == '未认证') fixture.authenticated = false;
      if (outside == '不完整') fixture.complete = false;
      if (outside == '忙碌') fixture.busy = true;
      if (outside == '真实API无完整会话') fixture.api.setCookie('');
      if (outside == '匿名') {
        fixture.api.setCookie('');
        fixture.dio.options.headers.remove('Authorization');
        fixture.authenticated = false;
        fixture.complete = false;
        fixture.publicScope = false;
      }
      final outcome = await _capture(
        fixture.resolve(
          enabled: outside != '未启用',
          defaults: outside == '默认参数',
          windows: outside != '非Windows',
          smartBalanced: outside != '非智能',
          official: outside != '非官方',
          songPlatform: outside == '非QQ'
              ? PlatformType.netease
              : PlatformType.qq,
          purpose: outside == '下载'
              ? CustomSourcePurpose.download
              : CustomSourcePurpose.play,
        ),
      );
      _noRepair(fixture, outcome);
      expect(sourceFailure(outcome.error!).code, 'url');
      expect(fixture.streams, hasLength(1));
      expect(_body(fixture.streams.single).containsKey('req_0'), isFalse);
    });
  }

  for (final quality in AudioLevel.values.where(
    (value) => value != AudioLevel.low,
  )) {
    test('A04 ${quality.name}不扩大标准档修复范围', () async {
      final fixture = _fixture();
      _noRepair(fixture, await _capture(fixture.resolve(quality: quality)));
      expect(fixture.streams, hasLength(1));
    });
  }

  final rejectedResponses = <(String, void Function(_Reply))>[
    ('无外层码', (reply) => reply.outerCode = null),
    ('无模块码', (reply) => reply.streamCode = null),
    ('无单曲码', (reply) => reply.itemCode = null),
    ('外层错误', (reply) => reply.outerCode = 1),
    ('模块错误', (reply) => reply.streamCode = 1),
    ('单曲拒绝', (reply) => reply.itemCode = 1),
    ('真假值状态码', (reply) => reply.itemCode = false),
    ('无返回MID', (reply) => reply.includeMid = false),
    ('MID不符', (reply) => reply.returnedMid = _secondId),
    ('空项目', (reply) => reply.itemCount = 0),
    ('多项目', (reply) => reply.itemCount = 2),
    ('空地址', (reply) => reply.purl = ''),
    ('试听对象', (reply) => reply.trial = {'duration': 30}),
    ('试听假值仍非空', (reply) => reply.trial = false),
    ('无签名查询', (reply) => reply.purl = 'M500media_$_firstId.mp3'),
    (
      '仅opaque不是签名',
      (reply) => reply.purl = 'M500media_$_firstId.mp3?opaque=fixture',
    ),
    ('空签名', (reply) => reply.purl = 'M500media_$_firstId.mp3?vkey='),
    (
      '重复签名',
      (reply) => reply.purl = 'M500media_$_firstId.mp3?$_query&vkey=second',
    ),
    ('entry签名不符', (reply) => reply.entrySignature = 'different'),
    ('entry空签名', (reply) => reply.entrySignature = ''),
    ('entry空值', (reply) => reply.entrySignature = null),
    ('错误文件', (reply) => reply.purl = 'M500different.mp3?$_query'),
    ('请求回显不能替代资源', (reply) => reply.purl = 'M800media_$_firstId.mp3?$_query'),
    ('错误媒体后缀', (reply) => reply.purl = 'M500media_$_firstId.flac?$_query'),
    ('路径穿越', (reply) => reply.purl = '../M500media_$_firstId.mp3?$_query'),
    (
      '编码路径穿越',
      (reply) => reply.purl = '%2e%2e/M500media_$_firstId.mp3?$_query',
    ),
    (
      '路径反斜杠',
      (reply) => reply.purl =
          r'..\'
          'M500media_$_firstId.mp3?$_query',
    ),
    ('路径控制字符', (reply) => reply.purl = 'bad\n/M500media_$_firstId.mp3?$_query'),
    ('fragment', (reply) => reply.purl = '${reply.signed}#fragment'),
    (
      'authority伪装',
      (reply) => reply.purl = '//outside.example/${reply.signed}',
    ),
  ];
  for (final (name, change) in rejectedResponses) {
    test('A05 $name不补基址、不借文件回显或目录权限伪造授权', () async {
      final fixture = _fixture();
      change(fixture.replies[_firstId]!);
      final outcome = await _capture(fixture.resolve());
      _noRepair(fixture, outcome);
      expect(fixture.streams, hasLength(1));
      expect(fixture.evidence, isEmpty);
    });
  }

  for (final failure in [
    ('外层登录失效', 200, 1000, 0, 'loginExpired'),
    ('模块登录失效', 200, 0, 1000, 'loginExpired'),
    ('HTTP401', 401, 0, 0, 'loginExpired'),
    ('HTTP503', 503, 0, 0, 'serverError'),
  ]) {
    test('A06 ${failure.$1}保留原错误分类且不发补址请求', () async {
      final fixture = _fixture();
      final reply = fixture.replies[_firstId]!;
      reply.streamStatus = failure.$2;
      reply.outerCode = failure.$3;
      reply.streamCode = failure.$4;
      final outcome = await _capture(fixture.resolve());
      _noRepair(fixture, outcome);
      expect(sourceFailure(outcome.error!).code, failure.$5);
      expect(fixture.evidence, isEmpty);
    });
  }

  test('A07 可信HTTPS优先，根相对地址不继承基址目录且查询逐字保留', () async {
    final fixture = _fixture();
    final reply = fixture.replies[_firstId]!;
    reply.purl = '/${reply.signed}';
    reply.dispatchBases = [
      'http://first.qqmusic.qq.com/',
      'https://outside.example/',
      'https://second.qqmusic.qq.com/music/',
    ];
    expect(
      (await fixture.resolve()).url.toString(),
      'https://second.qqmusic.qq.com/${reply.signed}',
    );
    expect(fixture.dispatches, hasLength(1));
  });

  test('A07 合法相对目录保留，可信HTTP调度仅升级协议', () async {
    final fixture = _fixture();
    final reply = fixture.replies[_firstId]!;
    reply.purl = 'media/${reply.signed}';
    reply.dispatchBases = ['http://account.qqmusic.qq.com/music/'];
    expect(
      (await fixture.resolve()).url.toString(),
      'https://account.qqmusic.qq.com/music/media/${reply.signed}',
    );
  });

  for (final base in [
    'https://outside.example/',
    'https://qqmusic.qq.com.evil.example/',
    'https://notqqmusic.qq.com/',
    'https://127.0.0.1/',
    'https://user@account.qqmusic.qq.com/',
    'https://account.qqmusic.qq.com:443/',
    'https://account.qqmusic.qq.com:444/',
    'https://account.qqmusic.qq.com/../',
    'https://account.qqmusic.qq.com/%2e%2e/',
    'https://account.qqmusic.qq.com/path\\',
    'https://account.qqmusic.qq.com/path\n',
    'https://account.qqmusic.qq.com/?key=fixture',
    'https://account.qqmusic.qq.com/#fragment',
    '//account.qqmusic.qq.com/',
    'ftp://account.qqmusic.qq.com/',
  ]) {
    test('A08 不向不可信调度基址交付签名：${jsonEncode(base)}', () async {
      final fixture = _fixture();
      fixture.replies[_firstId]!.dispatchBases = [base];
      final outcome = await _capture(fixture.resolve());
      expect(outcome.resolved, isNull);
      expect(outcome.error, isNotNull);
      expect(fixture.dispatches, hasLength(1));
      expect(fixture.streams, hasLength(1));
      expect(fixture.evidence, isEmpty);
    });
  }

  final failedDispatches = <(String, void Function(_Reply))>[
    ('无外层码', (reply) => reply.dispatchOuterCode = null),
    ('外层拒绝', (reply) => reply.dispatchOuterCode = 1),
    ('无模块', (reply) => reply.dispatchModule = false),
    ('无模块码', (reply) => reply.dispatchCode = null),
    ('模块拒绝', (reply) => reply.dispatchCode = 1),
    ('无data', (reply) => reply.dispatchData = false),
    ('无基址', (reply) => reply.dispatchBases = null),
    ('空基址', (reply) => reply.dispatchBases = <String>[]),
    (
      '错误基址类型',
      (reply) => reply.dispatchBases = 'https://account.qqmusic.qq.com/',
    ),
    ('HTTP401', (reply) => reply.dispatchStatus = 401),
    ('HTTP503', (reply) => reply.dispatchStatus = 503),
    ('传输超时', (reply) => reply.dispatchError = DioExceptionType.receiveTimeout),
  ];
  for (final (name, change) in failedDispatches) {
    test('A09 调度$name不重取vkey、不重试、不交付或发布成功证据', () async {
      final fixture = _fixture();
      change(fixture.replies[_firstId]!);
      final outcome = await _capture(fixture.resolve());
      expect(outcome.resolved, isNull);
      expect(outcome.error, isNotNull);
      expect(fixture.streams, hasLength(1));
      expect(fixture.dispatches, hasLength(1));
      expect(fixture.evidence, isEmpty);
      expect(fixture.api.cookie, _cookie);
    });
  }

  test('A10 已取消请求不发详情、vkey或调度', () async {
    final fixture = _fixture();
    final token = CancelToken()..cancel();
    final outcome = await _capture(fixture.resolve(token: token));
    expect(sourceFailure(outcome.error!).code, 'requestCancelled');
    expect(fixture.requests, isEmpty);
    expect(fixture.evidence, isEmpty);
  });

  for (final phase in ['详情', 'vkey', '调度', '最终交付']) {
    test('A10 $phase期间取消后迟到结果与全局来源证据均不交付', () async {
      final fixture = _fixture();
      final token = CancelToken();
      final reply = fixture.replies[_firstId]!;
      final barrier = Completer<void>();
      final started = switch (phase) {
        '详情' => reply.detailStarted,
        'vkey' => reply.streamStarted,
        '调度' => reply.dispatchStarted,
        _ => fixture.resultStarted,
      };
      switch (phase) {
        case '详情':
          reply.detailBarrier = barrier;
        case 'vkey':
          reply.streamBarrier = barrier;
        case '调度':
          reply.dispatchBarrier = barrier;
        case '最终交付':
          fixture.resultBarrier = barrier;
      }
      final pending = _capture(fixture.resolve(token: token));
      await _waitPhase(started, pending);
      expect(fixture.evidence, isEmpty);
      token.cancel();
      barrier.complete();
      final outcome = await pending;
      expect(outcome.resolved, isNull);
      expect(sourceFailure(outcome.error!).code, 'requestCancelled');
      expect(fixture.evidence, isEmpty);
      expect(fixture.streams, hasLength(phase == '详情' ? 0 : 1));
      expect(
        fixture.dispatches,
        hasLength(phase == '调度' || phase == '最终交付' ? 1 : 0),
      );
    });
  }

  for (final phase in ['vkey', '调度', '最终交付']) {
    for (final field in [
      'authenticated',
      'complete',
      'busy',
      'epoch',
      'revision',
      'cookie',
    ]) {
      test('A11 $phase期间$field变化，原账户迟到结果及证据不交付', () async {
        final fixture = _fixture();
        final reply = fixture.replies[_firstId]!;
        final barrier = Completer<void>();
        if (phase == 'vkey') reply.streamBarrier = barrier;
        if (phase == '调度') reply.dispatchBarrier = barrier;
        if (phase == '最终交付') fixture.resultBarrier = barrier;
        final started = switch (phase) {
          'vkey' => reply.streamStarted,
          '调度' => reply.dispatchStarted,
          _ => fixture.resultStarted,
        };
        final pending = _capture(fixture.resolve());
        await _waitPhase(started, pending);
        switch (field) {
          case 'authenticated':
            fixture.authenticated = false;
          case 'complete':
            fixture.complete = false;
          case 'busy':
            fixture.busy = true;
          case 'epoch':
            fixture.epoch++;
          case 'revision':
            fixture.revision++;
          case 'cookie':
            fixture.api.setCookie('qm_keyst=another-offline-key');
        }
        barrier.complete();
        final outcome = await pending;
        expect(outcome.resolved, isNull);
        expect(sourceFailure(outcome.error!).code, 'requestCancelled');
        expect(fixture.dispatches, hasLength(phase == 'vkey' ? 0 : 1));
        expect(fixture.evidence, isEmpty);
      });
    }
  }

  test('A12 并发曲目不共享签名、取消、调度结果或发布队列', () async {
    final fixture = _fixture();
    final first = fixture.replies[_firstId]!;
    final barrier = Completer<void>();
    first.dispatchBarrier = barrier;
    final firstToken = CancelToken();
    final secondToken = CancelToken();
    final pending = _capture(fixture.resolve(token: firstToken));
    await _waitPhase(first.dispatchStarted, pending);
    final second = await fixture.resolve(id: _secondId, token: secondToken);
    expect(second.url.path, '/M500media_$_secondId.mp3');
    expect(fixture.evidence.map((info) => info.songId), [_secondId]);
    firstToken.cancel();
    barrier.complete();
    final cancelled = await pending;
    expect(sourceFailure(cancelled.error!).code, 'requestCancelled');
    expect(fixture.evidence.map((info) => info.songId), [_secondId]);
    expect(fixture.streams, hasLength(2));
    expect(fixture.dispatches, hasLength(2));
    expect(secondToken.isCancelled, isFalse);
  });

  test('A12 作用域所有者隔离，同Zone另一API实例不能借补址资格', () async {
    final owner = _fixture();
    final other = _fixture();
    final token = CancelToken();
    owner.tokens.add(token);
    final outcome = await _capture(
      owner.api.withAuthenticatedStandardPlayback(
        _song,
        _candidate(),
        token,
        () => other.resolve(enabled: false, token: token),
        windows: true,
        smartBalanced: true,
      ),
    );
    _noRepair(other, outcome);
    expect(owner.requests, isEmpty);
  });

  test('A13 原请求与追加调度同Token、Quick、外层Zone且预算只递减', () async {
    final fixture = _fixture();
    fixture.replies[_firstId]!.streamDelay = const Duration(milliseconds: 25);
    await runZoned(
      () => fixture.resolve(timeout: const Duration(seconds: 2)),
      zoneValues: {fixture.zoneKey: fixture.sentinel},
    );
    final stream = fixture.streams.single;
    final dispatch = fixture.dispatches.single;
    expect(stream.extra['ik.quickSourceScope'], isNotNull);
    expect(
      dispatch.extra['ik.quickSourceScope'],
      same(stream.extra['ik.quickSourceScope']),
    );
    expect(dispatch.cancelToken, same(stream.cancelToken));
    expect(
      dispatch.receiveTimeout!.inMicroseconds,
      lessThan(stream.receiveTimeout!.inMicroseconds),
    );
    expect(dispatch.receiveTimeout!.inMicroseconds, greaterThan(0));
    expect(fixture.requestZones, everyElement(same(fixture.sentinel)));
    expect(fixture.evidenceZones, [same(fixture.sentinel)]);
  });

  test('A13 原vkey耗尽Quick期限后不得给调度另开预算', () async {
    final fixture = _fixture();
    final reply = fixture.replies[_firstId]!;
    final barrier = Completer<void>();
    reply.streamBarrier = barrier;
    final pending = _capture(
      fixture.resolve(timeout: const Duration(milliseconds: 300)),
    );
    await _waitPhase(reply.streamStarted, pending);
    await Future<void>.delayed(const Duration(milliseconds: 350));
    barrier.complete();
    final outcome = await pending;
    expect(outcome.resolved, isNull);
    expect(outcome.error, isNotNull);
    expect(fixture.streams, hasLength(1));
    expect(fixture.dispatches, isEmpty);
    expect(fixture.evidence, isEmpty);
  });

  test('A13 追加调度沿用失败主机集合，不重复访问已失败主机', () async {
    final fixture = _fixture();
    fixture.beforeStreamReply = (_) {
      fixture.failedHosts.add(Uri.parse(QqEndpoints.musicu).host);
    };
    final outcome = await _capture(fixture.resolve());
    expect(outcome.resolved, isNull);
    expect(outcome.error, isNotNull);
    expect(fixture.streams, hasLength(1));
    expect(fixture.dispatches, isEmpty);
    expect(fixture.evidence, isEmpty);
  });

  test('A14 非作用域发布回调同步执行，保持旧调用语义', () {
    final fixture = _fixture();
    var published = false;
    fixture.api.publishAuthenticatedResolution(() => published = true);
    expect(published, isTrue);
  });

  test('A14 请求最终失败不发布已缓冲证据，也不掩盖原异常对象', () async {
    final fixture = _fixture();
    final token = CancelToken();
    fixture.tokens.add(token);
    const failure = SourceFailure('url', SourceStrings.invalidUrl);
    var published = false;
    await expectLater(
      fixture.api.withAuthenticatedStandardPlayback<void>(
        _song,
        _candidate(),
        token,
        () async {
          fixture.api.publishAuthenticatedResolution(() => published = true);
          throw failure;
        },
        windows: true,
        smartBalanced: true,
      ),
      throwsA(same(failure)),
    );
    expect(published, isFalse);
    expect(fixture.requests, isEmpty);
  });
}
