import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/core/network/api_exception.dart';
import 'package:mconnect/core/network/platform_http.dart';
import 'package:mconnect/l10n/source_strings.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/platform/qq/qq_endpoints.dart';
import 'package:mconnect/video_app/custom_source/custom_source_models.dart';
import 'package:mconnect/video_app/data/ik_qq_guest_standard_recovery.dart';
import 'package:mconnect/video_app/data/video_qq_playback_api.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';
import 'package:mconnect/video_app/multi_source/quick_source_transport.dart';
import 'package:mconnect/video_app/multi_source/source_coordinator.dart';
import 'package:mconnect/video_app/multi_source/source_service.dart';
import 'package:mconnect/video_app/playback/video_platforms.dart';

const _songId = 'guest-one';
const _otherId = 'guest-two';
const _qrCookie = 'qrsig=guest-fixture';
const _urlFailure = SourceFailure('url', SourceStrings.invalidUrl);

class _NoScripts extends Fake implements LxSourceEngine {}

class _Adapter implements HttpClientAdapter {
  _Adapter(this.reply);

  final Future<ResponseBody> Function(RequestOptions) reply;
  bool closed = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => reply(options);

  @override
  void close({bool force = false}) => closed = true;
}

class _Reply {
  _Reply(this.mid, this.numericId);

  final String mid;
  final int numericId;
  int? detailOuterCode = 0;
  int? detailCode = 0;
  int? pay = 0;
  String? detailMid;
  String? mediaMid;
  bool hasFile = true;
  bool polluteNumericAlias = false;
  int detailStatus = 200;
  int streamStatus = 200;
  int streamCode = 0;
  int dispatchCode = 0;
  int itemCode = 0;
  bool trial = false;
  String? purl;
  String? streamMid;
  List<String> dispatchBases = ['http://guest.qqmusic.qq.com/'];
  Completer<void>? detailBarrier;
  Completer<void>? streamBarrier;
  final detailStarted = Completer<void>();
  final streamStarted = Completer<void>();
}

class _Outcome {
  const _Outcome({this.resolved, this.error});

  final ResolvedSource? resolved;
  final Object? error;
}

class _Fixture {
  _Fixture() {
    legacyDio = createPlatformDio(
      platform: PlatformType.qq,
      headers: {'X-Account-Only': 'must-not-copy'},
    )..httpClientAdapter = _Adapter(_legacyResponse);
    QuickSourceTransport.install(legacyDio);
    legacyApi = IkPublicStandardQqApi(dio: legacyDio);
    legacyPlatform = VideoQqPlatform(api: legacyApi);
    legacyService = MultiSourceService(
      platformResolver: (_) => legacyPlatform,
      engine: _NoScripts(),
      officialResolve: (song, candidate, token) =>
          legacyApi.withPublicStandardPlayback(
            token,
            () =>
                legacyPlatform.getSongUrl(song.id, quality: candidate.quality),
          ),
    );
    recovery = IkQqGuestStandardRecovery(
      resolve: _resolveOriginal,
      session: snapshot,
      onResolved: (info) {
        evidence.add(info);
        evidenceZones.add(Zone.current[evidenceZoneKey]);
      },
      httpClientAdapter: () {
        final adapter = _Adapter(_guestResponse);
        guestAdapters.add(adapter);
        return adapter;
      },
    );
  }

  final token = CancelToken();
  final tokens = <CancelToken>{};
  final failedHosts = <String>{};
  final originalRequests = <RequestOptions>[];
  final guestRequests = <RequestOptions>[];
  final guestAdapters = <_Adapter>[];
  final evidence = <VideoStreamInfo>[];
  final evidenceZoneKey = Object();
  final evidenceSentinel = Object();
  final originalZones = <Object?>[];
  final guestZones = <Object?>[];
  final evidenceZones = <Object?>[];
  final replies = {_songId: _Reply(_songId, 1), _otherId: _Reply(_otherId, 2)};
  late final Dio legacyDio;
  late final IkPublicStandardQqApi legacyApi;
  late final VideoQqPlatform legacyPlatform;
  late final MultiSourceService legacyService;
  late final IkQqGuestStandardRecovery recovery;
  bool authenticated = false;
  bool complete = false;
  bool busy = false;
  int epoch = 3;
  int revision = 7;
  int originalCalls = 0;
  Object? originalError = _urlFailure;
  ResolvedSource? originalResult;
  bool useLegacyApi = false;
  bool touchOriginalTransport = false;
  Duration originalDelay = Duration.zero;
  void Function()? beforeOriginalResult;

  IkQqGuestSession snapshot() => IkQqGuestSession(
    authenticated: authenticated,
    complete: complete || legacyApi.hasCompleteMusicSession,
    busy: busy,
    epoch: epoch,
    revision: revision + legacyApi.personalDailySessionChanges.value,
  );

  List<RequestOptions> get guestStreams => guestRequests
      .where((request) => _body(request).containsKey('req_1'))
      .toList();

  List<RequestOptions> get guestDetails => guestRequests
      .where((request) => !_body(request).containsKey('req_1'))
      .toList();

  Future<ResolvedSource> _resolveOriginal(
    Song song,
    SourceCandidate candidate,
    CancelToken requestToken,
  ) async {
    originalCalls++;
    originalZones.add(Zone.current[evidenceZoneKey]);
    if (touchOriginalTransport) {
      await legacyDio.get(
        '${QqEndpoints.musicu}/fixture-deadline',
        cancelToken: requestToken,
      );
    }
    if (originalDelay > Duration.zero) {
      await Future<void>.delayed(originalDelay);
    }
    beforeOriginalResult?.call();
    if (requestToken.isCancelled) throw requestToken.cancelError!;
    if (useLegacyApi) {
      return legacyService.resolve(song, candidate, requestToken);
    }
    final failure = originalError;
    if (failure != null) throw failure;
    return originalResult!;
  }

  Future<ResolvedSource> resolve({
    String id = _songId,
    PlatformType platform = PlatformType.qq,
    AudioLevel quality = AudioLevel.low,
    bool official = true,
    bool windows = true,
    bool smartBalanced = true,
    CustomSourcePurpose purpose = CustomSourcePurpose.play,
    CancelToken? requestToken,
    Duration timeout = const Duration(seconds: 5),
  }) {
    final activeToken = requestToken ?? token;
    tokens.add(activeToken);
    return QuickSourceTransport.run(
      activeToken,
      () => recovery.resolveStandard(
        Song(id: id, name: '访客隔离离线夹具', platform: platform, artists: const []),
        SourceCandidate(
          id: official ? 'official' : 'custom',
          name: '离线夹具',
          quality: quality,
          official: official,
        ),
        activeToken,
        windows: windows,
        smartBalanced: smartBalanced,
        purpose: purpose,
      ),
      failedHosts: failedHosts,
      timeout: timeout,
    );
  }

  Future<ResponseBody> _legacyResponse(RequestOptions options) async {
    originalRequests.add(options);
    if (options.path == QqEndpoints.qrShow) {
      return ResponseBody.fromBytes(
        [137, 80, 78, 71],
        200,
        headers: {
          Headers.contentTypeHeader: ['image/png'],
          'set-cookie': ['$_qrCookie; Path=/; HttpOnly'],
        },
      );
    }
    if (options.uri.path.endsWith('/fixture-deadline')) return _json({});
    final body = _body(options);
    final mid = body.containsKey('req_1')
        ? (body['req_1']['param']['songmid'] as List).single as String
        : body['req_0']['param']['song_mid'] as String;
    return body.containsKey('req_1')
        ? _json({
            'code': 0,
            if (body.containsKey('req_0'))
              'req_0': {
                'code': 0,
                'data': {
                  'sip': ['http://legacy.qqmusic.qq.com/'],
                },
              },
            'req_1': {
              'code': 0,
              'data': {
                'sip': [],
                'midurlinfo': [
                  {
                    'result': 0,
                    'songmid': mid,
                    'purl': 'M500legacy_$mid.mp3?opaque=fixture',
                  },
                ],
              },
            },
          })
        : _json({
            'code': 0,
            'req_0': {
              'code': 0,
              'data': {
                'track_info': {
                  'id': 1,
                  'mid': mid,
                  'file': {'media_mid': 'legacy_$mid'},
                  'pay': {'pay_play': 0},
                },
              },
            },
          });
  }

  Future<ResponseBody> _guestResponse(RequestOptions options) async {
    guestRequests.add(options);
    guestZones.add(Zone.current[evidenceZoneKey]);
    final body = _body(options);
    final stream = body.containsKey('req_1');
    final param = body[stream ? 'req_1' : 'req_0']['param'] as Map;
    final id = stream
        ? (param['songmid'] as List).single as String
        : '${param['song_mid'] ?? param['song_id']}';
    final reply =
        replies[id] ??
        replies.values.singleWhere(
          (value) =>
              '${value.numericId}' == id ||
              value.polluteNumericAlias && id == 'other-mid',
        );
    if (!stream) {
      if (!reply.detailStarted.isCompleted) reply.detailStarted.complete();
      await reply.detailBarrier?.future;
      return _json({
        if (reply.detailOuterCode != null) 'code': reply.detailOuterCode,
        'req_0': {
          if (reply.detailCode != null) 'code': reply.detailCode,
          'data': {
            'track_info': {
              'id': reply.numericId,
              'mid': reply.detailMid ?? reply.mid,
              'type': 0,
              if (reply.hasFile)
                'file': {'media_mid': reply.mediaMid ?? 'guest_${reply.mid}'},
              if (reply.pay != null) 'pay': {'pay_play': reply.pay},
            },
            if (reply.polluteNumericAlias)
              'related_track': {
                'id': reply.numericId,
                'mid': 'other-mid',
                'file': {'media_mid': 'other-media'},
                'pay': {'pay_play': 1},
              },
          },
        },
      }, status: reply.detailStatus);
    }
    if (!reply.streamStarted.isCompleted) reply.streamStarted.complete();
    await reply.streamBarrier?.future;
    final filename = (param['filename'] as List).single as String;
    return _json({
      'code': 0,
      if (body.containsKey('req_0'))
        'req_0': {
          'code': reply.dispatchCode,
          'data': {'sip': reply.dispatchBases},
        },
      'req_1': {
        'code': reply.streamCode,
        'data': {
          'sip': [],
          'midurlinfo': [
            {
              'result': reply.itemCode,
              'songmid': reply.streamMid ?? reply.mid,
              'purl': reply.purl ?? '$filename?opaque=guest%2Bfixture',
              'br': 128000,
              if (reply.trial) 'freeTrialInfo': {'duration': 15},
            },
          ],
        },
      },
    }, status: reply.streamStatus);
  }

  void close() {
    token.cancel();
    for (final activeToken in tokens) {
      activeToken.cancel();
    }
    for (final reply in replies.values) {
      for (final barrier in [reply.detailBarrier, reply.streamBarrier]) {
        if (barrier != null && !barrier.isCompleted) barrier.complete();
      }
    }
    legacyDio.close(force: true);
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
  Future<_Outcome> result,
) async {
  final reached = await Future.any<bool>([
    started.future.then((_) => true),
    result.then((_) => false),
  ]);
  expect(reached, isTrue, reason: '应进入受限访客阶段，不能在原无效地址处终止');
}

void _expectClosed(_Fixture fixture) {
  expect(fixture.guestAdapters, isNotEmpty);
  expect(fixture.guestAdapters.every((adapter) => adapter.closed), isTrue);
}

void main() {
  test('R01 真实二维码残留后普通曲恢复HTTPS且不改原Cookie', () async {
    final fixture = _fixture()..useLegacyApi = true;
    final original = await fixture.resolve();
    expect(original.url.host, 'legacy.qqmusic.qq.com');
    expect(fixture.guestAdapters, isEmpty);
    expect(await fixture.legacyApi.getQrImage(), isNotEmpty);
    expect(await fixture.legacyPlatform.getUserInfo(), isNull);
    expect(fixture.legacyApi.hasCompleteMusicSession, isFalse);
    expect(fixture.legacyApi.cookie, _qrCookie);

    final recovered = await fixture.resolve();
    expect(recovered.url.host, 'guest.qqmusic.qq.com');
    expect(recovered.url.scheme, 'https');
    expect(recovered.url.path, '/M500guest_guest-one.mp3');
    expect(recovered.format, 'mp3');
    expect(recovered.bitrate, 128000);
    expect(fixture.originalCalls, 2);
    expect(fixture.guestDetails, hasLength(1));
    expect(fixture.guestStreams, hasLength(1));
    expect(fixture.legacyApi.cookie, _qrCookie);
    expect(fixture.legacyDio.options.headers['cookie'], _qrCookie);
    expect(fixture.evidence.single.songId, _songId);
    _expectClosed(fixture);
  });

  test('R02 原成功对象原样返回且绝不创建访客客户端', () async {
    final fixture = _fixture()..originalError = null;
    final original = ResolvedSource(
      const SourceCandidate(
        id: 'official',
        name: '原有效来源',
        quality: AudioLevel.low,
        official: true,
      ),
      Uri.parse('https://existing.example/original.mp3'),
      format: 'mp3',
      bitrate: 192000,
    );
    fixture.originalResult = original;
    expect(await fixture.resolve(), same(original));
    expect(fixture.originalCalls, 1);
    expect(fixture.guestAdapters, isEmpty);
    expect(fixture.evidence, isEmpty);
  });

  final errors = <String, Object>{
    '网络': const SourceFailure('network', '离线网络夹具'),
    '超时': TimeoutException('离线超时夹具'),
    '登录失效': LoginExpiredException(),
    '会员': NoVipMembershipException('QQ'),
    '音质': QualityNotAvailableException(),
    '取消': RequestCancelledException(),
    '相同文案但非URL类型': ApiException(message: SourceStrings.invalidUrl),
    '未知': StateError('离线未知夹具'),
  };
  for (final entry in errors.entries) {
    test('R03 原${entry.key}错误原样保留，不触发访客回退', () async {
      final fixture = _fixture()..originalError = entry.value;
      await expectLater(fixture.resolve(), throwsA(same(entry.value)));
      expect(fixture.originalCalls, 1);
      expect(fixture.guestAdapters, isEmpty);
      expect(fixture.evidence, isEmpty);
    });
  }

  for (final state in ['已认证', '完整会话', '恢复或切换中']) {
    test('R04 $state的无效地址不进入访客链', () async {
      final fixture = _fixture();
      fixture.authenticated = state == '已认证';
      fixture.complete = state == '完整会话';
      fixture.busy = state == '恢复或切换中';
      await expectLater(fixture.resolve(), throwsA(same(_urlFailure)));
      expect(fixture.originalCalls, 1);
      expect(fixture.guestAdapters, isEmpty);
    });
  }

  for (final mode in ['Android等非Windows', '非智能均衡', '下载', '非官方']) {
    test('R04 $mode仍只执行原路', () async {
      final fixture = _fixture();
      await expectLater(
        fixture.resolve(
          windows: mode != 'Android等非Windows',
          smartBalanced: mode != '非智能均衡',
          purpose: mode == '下载'
              ? CustomSourcePurpose.download
              : CustomSourcePurpose.play,
          official: mode != '非官方',
        ),
        throwsA(same(_urlFailure)),
      );
      expect(fixture.originalCalls, 1);
      expect(fixture.guestAdapters, isEmpty);
    });
  }

  for (final quality in AudioLevel.values.where(
    (quality) => quality != AudioLevel.low,
  )) {
    test('R04 非标准${quality.name}不进入访客链', () async {
      final fixture = _fixture();
      await expectLater(
        fixture.resolve(quality: quality),
        throwsA(same(_urlFailure)),
      );
      expect(fixture.guestAdapters, isEmpty);
    });
  }

  for (final platform in PlatformType.values.where(
    (platform) => platform != PlatformType.qq,
  )) {
    test('R04 非QQ平台${platform.name}不进入访客链', () async {
      final fixture = _fixture();
      await expectLater(
        fixture.resolve(platform: platform),
        throwsA(same(_urlFailure)),
      );
      expect(fixture.guestAdapters, isEmpty);
    });
  }

  test('R04 缺省参数不启用新增恢复行为', () async {
    final fixture = _fixture();
    await expectLater(
      fixture.recovery.resolveStandard(
        const Song(
          id: _songId,
          name: '缺省行为夹具',
          platform: PlatformType.qq,
          artists: [],
        ),
        const SourceCandidate(
          id: 'official',
          name: 'QQ',
          quality: AudioLevel.low,
          official: true,
        ),
        fixture.token,
      ),
      throwsA(same(_urlFailure)),
    );
    expect(fixture.originalCalls, 1);
    expect(fixture.guestAdapters, isEmpty);
  });

  test('R05 原路失败前账号已改变时不启动访客请求', () async {
    final fixture = _fixture();
    fixture.beforeOriginalResult = () {
      fixture.authenticated = true;
      fixture.epoch++;
    };
    await expectLater(fixture.resolve(), throwsA(same(_urlFailure)));
    expect(fixture.guestAdapters, isEmpty);
  });

  test('R06 访客请求不复制Cookie授权头或旧元数据', () async {
    final fixture = _fixture();
    fixture.legacyApi.restoreCookie(_qrCookie);
    fixture.legacyDio.options.headers['Authorization'] =
        'synthetic-authorization';
    fixture.legacyApi.metadata.capture({
      'id': 1,
      'mid': _songId,
      'file': {'media_mid': 'account-cache'},
      'pay': {'pay_play': 0},
    });
    final recovered = await fixture.resolve();
    expect(recovered.url.path, '/M500guest_guest-one.mp3');
    expect(fixture.guestRequests, hasLength(2));
    for (final request in fixture.guestRequests) {
      expect(request.method, 'POST');
      expect(request.uri.origin, Uri.parse(QqEndpoints.musicu).origin);
      final headerNames = request.headers.keys.map((key) => key.toLowerCase());
      expect(headerNames, isNot(contains('cookie')));
      expect(headerNames, isNot(contains('authorization')));
      expect(headerNames, isNot(contains('x-account-only')));
      expect(request.headers['Referer'], 'https://y.qq.com/');
      expect(request.headers['Origin'], 'https://y.qq.com');
      expect(request.cancelToken, same(fixture.token));
      expect(request.extra['video.sessionEpoch.qq'], isNull);
    }
    final batch = _body(fixture.guestStreams.single);
    expect(batch['comm']['uin'], '0');
    expect(batch['comm']['authst'], isNull);
    expect(batch['req_1']['param']['uin'], '0');
    expect(batch['req_0']['param']['guid'], batch['req_1']['param']['guid']);
    expect(fixture.legacyApi.cookie, _qrCookie);
    expect(
      fixture.legacyDio.options.headers['Authorization'],
      'synthetic-authorization',
    );
    expect(
      fixture.legacyApi.metadata.lookup(_songId)?.mediaMid,
      'account-cache',
    );
    _expectClosed(fixture);
  });

  for (final invalid in [
    '缺pay',
    '付费',
    'MID不符',
    '缺文件',
    '详情HTTP失败',
    '详情模块失败',
    '详情批次失败',
    '详情缺模块码',
    '详情缺批次码',
  ]) {
    test('R07 新鲜资格$invalid即停止，不能借合法绝对地址继续取流', () async {
      final fixture = _fixture();
      final reply = fixture.replies[_songId]!;
      reply.purl = 'https://guest.qqmusic.qq.com/M500guest_guest-one.mp3';
      switch (invalid) {
        case '缺pay':
          reply.pay = null;
        case '付费':
          reply.pay = 1;
        case 'MID不符':
          reply.detailMid = 'wrong-mid';
        case '缺文件':
          reply.hasFile = false;
        case '详情HTTP失败':
          reply.detailStatus = 503;
        case '详情模块失败':
          reply.detailCode = 1;
        case '详情批次失败':
          reply.detailOuterCode = 1;
        case '详情缺模块码':
          reply.detailCode = null;
        case '详情缺批次码':
          reply.detailOuterCode = null;
      }
      final outcome = await _capture(fixture.resolve());
      expect(outcome.error, isNotNull);
      expect(outcome.resolved, isNull);
      expect(fixture.guestDetails, hasLength(1));
      expect(fixture.guestStreams, isEmpty);
      expect(fixture.evidence, isEmpty);
      _expectClosed(fixture);
    });
  }

  test('R07 同曲第二次资格改收费不沿用第一次免费资格', () async {
    final fixture = _fixture();
    await fixture.resolve();
    fixture.evidence.clear();
    fixture.replies[_songId]!.pay = 1;
    final outcome = await _capture(fixture.resolve());
    expect(outcome.error, isNotNull);
    expect(fixture.guestDetails, hasLength(2));
    expect(fixture.guestStreams, hasLength(1));
    expect(fixture.guestAdapters, hasLength(2));
    expect(fixture.evidence, isEmpty);
    _expectClosed(fixture);
  });

  test('R07 数字ID别名被关联收费曲污染时不得借免费MID发出取流', () async {
    final fixture = _fixture();
    fixture.replies['free-mid'] = _Reply('free-mid', 7)
      ..mediaMid = 'free-media'
      ..polluteNumericAlias = true
      ..streamMid = 'other-mid'
      ..purl = 'https://guest.qqmusic.qq.com/M500other-media.mp3';
    final outcome = await _capture(fixture.resolve(id: '7'));
    expect(outcome.error, isNotNull);
    expect(outcome.resolved, isNull);
    expect(fixture.guestDetails, hasLength(1));
    expect(_body(fixture.guestDetails.single)['req_0']['param']['song_id'], 7);
    expect(fixture.guestStreams, isEmpty);
    expect(fixture.evidence, isEmpty);
    _expectClosed(fixture);
  });

  for (final status in [401, 503]) {
    test('R07 数字ID详情HTTP$status保留错误类型，不被缺元数据错误覆盖', () async {
      final fixture = _fixture();
      fixture.replies['free-mid'] = _Reply('free-mid', 7)
        ..mediaMid = 'free-media'
        ..detailStatus = status;
      final outcome = await _capture(fixture.resolve(id: '7'));
      expect(outcome.error, isNotNull);
      expect(outcome.resolved, isNull);
      expect(
        sourceFailure(outcome.error!).code,
        status == 401 ? 'loginExpired' : 'serverError',
      );
      expect(fixture.guestDetails, hasLength(1));
      expect(
        _body(fixture.guestDetails.single)['req_0']['param']['song_id'],
        7,
      );
      expect(fixture.guestStreams, isEmpty);
      expect(fixture.evidence, isEmpty);
      _expectClosed(fixture);
    });
  }

  for (final status in [200, 401, 503]) {
    test('R07 数字ID详情HTTP$status返回前会话改变仍按取消结束', () async {
      final fixture = _fixture();
      final barrier = Completer<void>();
      final reply = _Reply('free-mid', 7)
        ..mediaMid = 'free-media'
        ..detailStatus = status
        ..detailBarrier = barrier;
      fixture.replies['free-mid'] = reply;
      final pending = _capture(fixture.resolve(id: '7'));
      await _waitPhase(reply.detailStarted, pending);
      fixture.authenticated = true;
      fixture.epoch++;
      fixture.revision++;
      barrier.complete();
      final outcome = await pending;
      expect(outcome.resolved, isNull);
      expect(outcome.error, isNotNull);
      expect(sourceFailure(outcome.error!).code, 'requestCancelled');
      expect(fixture.guestDetails, hasLength(1));
      expect(fixture.guestStreams, isEmpty);
      expect(fixture.evidence, isEmpty);
      _expectClosed(fixture);
    });
  }

  test('R08 原解析、访客请求与成功证据回调保持同一外层Zone哨兵', () async {
    final fixture = _fixture();
    final reply = fixture.replies[_songId]!;
    final barrier = Completer<void>();
    reply.streamBarrier = barrier;
    final pending = runZoned(
      () => _capture(fixture.resolve()),
      zoneValues: {fixture.evidenceZoneKey: fixture.evidenceSentinel},
    );
    await _waitPhase(reply.streamStarted, pending);
    expect(fixture.evidence, isEmpty);
    expect(fixture.evidenceZones, isEmpty);
    barrier.complete();
    final outcome = await pending;
    expect(outcome.error, isNull);
    expect(outcome.resolved?.url.scheme, 'https');
    expect(fixture.originalZones, [same(fixture.evidenceSentinel)]);
    expect(fixture.guestZones, hasLength(2));
    expect(fixture.guestZones, everyElement(same(fixture.evidenceSentinel)));
    expect(fixture.evidenceZones, [same(fixture.evidenceSentinel)]);
    expect(fixture.evidence.single.songId, _songId);
    _expectClosed(fixture);
  });

  for (final invalid in [
    '试听',
    '外域绝对地址',
    'HTTP绝对地址',
    '非标准媒体',
    '调度不可信',
    '调度为空',
    '调度失败',
    '取流业务失败',
    '单曲失败',
    '取流MID不符',
  ]) {
    test('R08 $invalid不交付URL也不提交来源证据', () async {
      final fixture = _fixture();
      final reply = fixture.replies[_songId]!;
      switch (invalid) {
        case '试听':
          reply.trial = true;
        case '外域绝对地址':
          reply.purl = 'https://outside.example/M500guest_guest-one.mp3';
        case 'HTTP绝对地址':
          reply.purl = 'http://guest.qqmusic.qq.com/M500guest_guest-one.mp3';
        case '非标准媒体':
          reply.purl = 'https://guest.qqmusic.qq.com/M800guest_guest-one.mp3';
        case '调度不可信':
          reply.dispatchBases = ['https://outside.example/'];
        case '调度为空':
          reply.dispatchBases = [];
        case '调度失败':
          reply.dispatchCode = 1;
        case '取流业务失败':
          reply.streamCode = 1;
        case '单曲失败':
          reply.itemCode = 1;
        case '取流MID不符':
          reply.streamMid = 'different-mid';
      }
      final outcome = await _capture(fixture.resolve());
      expect(outcome.error, isNotNull);
      expect(outcome.resolved, isNull);
      expect(fixture.guestDetails, hasLength(1));
      expect(fixture.guestStreams, hasLength(1));
      expect(fixture.evidence, isEmpty);
      _expectClosed(fixture);
    });
  }

  test('R09 取消后不创建访客客户端', () async {
    final fixture = _fixture();
    fixture.token.cancel();
    final outcome = await _capture(fixture.resolve());
    expect(sourceFailure(outcome.error!).code, 'requestCancelled');
    expect(fixture.guestAdapters, isEmpty);
    expect(fixture.evidence, isEmpty);
  });

  for (final phase in ['详情', '取流']) {
    test('R09 $phase中取消后迟到响应不得提交证据', () async {
      final fixture = _fixture();
      final reply = fixture.replies[_songId]!;
      final barrier = Completer<void>();
      if (phase == '详情') {
        reply.detailBarrier = barrier;
      } else {
        reply.streamBarrier = barrier;
      }
      final pending = _capture(fixture.resolve());
      await _waitPhase(
        phase == '详情' ? reply.detailStarted : reply.streamStarted,
        pending,
      );
      expect(fixture.evidence, isEmpty);
      fixture.token.cancel();
      barrier.complete();
      final outcome = await pending;
      expect(outcome.resolved, isNull);
      expect(sourceFailure(outcome.error!).code, 'requestCancelled');
      expect(fixture.guestStreams, hasLength(phase == '详情' ? 0 : 1));
      expect(fixture.evidence, isEmpty);
      _expectClosed(fixture);
    });
  }

  for (final phase in ['详情', '取流']) {
    for (final changed in [
      'epoch',
      'revision',
      'authenticated',
      'complete',
      'busy',
    ]) {
      test('R10 $phase期间$changed改变后迟到结果不交付', () async {
        final fixture = _fixture();
        final reply = fixture.replies[_songId]!;
        final barrier = Completer<void>();
        if (phase == '详情') {
          reply.detailBarrier = barrier;
        } else {
          reply.streamBarrier = barrier;
        }
        final pending = _capture(fixture.resolve());
        await _waitPhase(
          phase == '详情' ? reply.detailStarted : reply.streamStarted,
          pending,
        );
        expect(fixture.evidence, isEmpty);
        switch (changed) {
          case 'epoch':
            fixture.epoch++;
          case 'revision':
            fixture.revision++;
          case 'authenticated':
            fixture.authenticated = true;
          case 'complete':
            fixture.complete = true;
          case 'busy':
            fixture.busy = true;
        }
        barrier.complete();
        final outcome = await pending;
        expect(outcome.resolved, isNull);
        expect(outcome.error, isNotNull);
        expect(fixture.guestStreams, hasLength(phase == '详情' ? 0 : 1));
        expect(fixture.evidence, isEmpty);
        _expectClosed(fixture);
      });
    }
  }

  test('R10 访客401不广播账户失效也不改变后来登录的状态', () async {
    final fixture = _fixture();
    final notices = <PlatformType>[];
    SessionExpiryReporter.handler = notices.add;
    addTearDown(SessionExpiryReporter.reset);
    final reply = fixture.replies[_songId]!;
    final barrier = Completer<void>();
    reply.streamBarrier = barrier;
    reply.streamStatus = 401;
    final pending = _capture(fixture.resolve());
    await _waitPhase(reply.streamStarted, pending);
    fixture.authenticated = true;
    fixture.epoch++;
    barrier.complete();
    final outcome = await pending;
    expect(outcome.error, isNotNull);
    expect(outcome.resolved, isNull);
    expect(notices, isEmpty);
    expect(fixture.authenticated, isTrue);
    expect(fixture.epoch, 4);
    expect(fixture.evidence, isEmpty);
    _expectClosed(fixture);
  });

  test('R11 并发曲目资格和证据隔离，付费曲不借普通曲结果', () async {
    final fixture = _fixture();
    final first = fixture.replies[_songId]!;
    final barrier = Completer<void>();
    first.detailBarrier = barrier;
    first.pay = 1;
    final firstToken = CancelToken();
    final secondToken = CancelToken();
    final pending = _capture(fixture.resolve(requestToken: firstToken));
    await _waitPhase(first.detailStarted, pending);
    final other = await fixture.resolve(
      id: _otherId,
      requestToken: secondToken,
    );
    expect(other.url.path, '/M500guest_guest-two.mp3');
    barrier.complete();
    expect((await pending).error, isNotNull);
    expect(fixture.guestDetails, hasLength(2));
    expect(fixture.guestStreams, hasLength(1));
    expect(fixture.guestStreams.single.cancelToken, same(secondToken));
    expect(fixture.evidence.single.songId, _otherId);
    expect(secondToken.isCancelled, isFalse);
    _expectClosed(fixture);
  });

  test('R12 原路与访客共用Quick作用域和递减期限，不重开预算', () async {
    final fixture = _fixture()
      ..touchOriginalTransport = true
      ..originalDelay = const Duration(milliseconds: 40);
    await fixture.resolve(timeout: const Duration(seconds: 2));
    final original = fixture.originalRequests.single;
    final guest = fixture.guestDetails.single;
    expect(original.extra['ik.quickSourceScope'], isNotNull);
    expect(
      guest.extra['ik.quickSourceScope'],
      same(original.extra['ik.quickSourceScope']),
    );
    expect(guest.cancelToken, same(original.cancelToken));
    expect(
      guest.receiveTimeout!.inMicroseconds,
      lessThan(original.receiveTimeout!.inMicroseconds),
    );
    expect(
      fixture.guestStreams.single.extra['ik.quickSourceScope'],
      same(original.extra['ik.quickSourceScope']),
    );
    _expectClosed(fixture);
  });

  test('R12 原路耗尽期限后访客不得获得新预算或发出HTTP', () async {
    final fixture = _fixture()
      ..originalDelay = const Duration(milliseconds: 50);
    final outcome = await _capture(
      fixture.resolve(timeout: const Duration(milliseconds: 10)),
    );
    expect(outcome.error, isNotNull);
    expect(outcome.resolved, isNull);
    expect(fixture.originalCalls, 1);
    expect(fixture.originalRequests, isEmpty);
    expect(fixture.guestRequests, isEmpty);
    expect(fixture.evidence, isEmpty);
  });

  test('R12 访客沿用本次失败主机集合，不重复访问已不可达主机', () async {
    final fixture = _fixture();
    fixture.beforeOriginalResult = () {
      fixture.failedHosts.add(Uri.parse(QqEndpoints.musicu).host);
    };
    final outcome = await _capture(fixture.resolve());
    expect(outcome.error, isNotNull);
    expect(outcome.resolved, isNull);
    expect(fixture.guestRequests, isEmpty);
    expect(fixture.evidence, isEmpty);
  });
}
