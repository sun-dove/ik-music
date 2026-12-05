import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/data/video_qq_playback_api.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';
import 'package:mconnect/video_app/multi_source/source_coordinator.dart';
import 'package:mconnect/video_app/multi_source/source_service.dart';
import 'package:mconnect/video_app/playback/video_platforms.dart';

class _NoScripts extends Fake implements LxSourceEngine {}

class _Fixture {
  static const signed = 'M500fixture.mp3?opaque=a%2Bb%2Fc%3D&x=1';
  String purl = signed;
  int? pay = 0, itemCode = 0;
  int? streamCode = 0, batchCode = 0;
  int dispatchCode = 0;
  int detailCode = 0;
  String detailMid = 'test-mid';
  String? returnedMid;
  bool trial = false;
  List<String> stream = [], dispatch = ['http://first.qqmusic.qq.com/'];
  final requestBodies = <Map<String, dynamic>>[];
  final token = CancelToken();
  final dio = Dio();
  late final api = IkPublicStandardQqApi(dio: dio);
  late final platform = VideoQqPlatform(api: api);
  Function()? beforeReply;
  Future<void> Function()? detailBarrier;

  _Fixture() {
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          final body = options.data as Map<String, dynamic>;
          requestBodies.add(body);
          if (!body.containsKey('req_1')) await detailBarrier?.call();
          final response = body.containsKey('req_1')
              ? {
                  if (batchCode != null) 'code': batchCode,
                  if (body.containsKey('req_0'))
                    'req_0': {
                      'code': dispatchCode,
                      'data': {'sip': dispatch},
                    },
                  'req_1': {
                    if (streamCode != null) 'code': streamCode,
                    'data': {
                      'sip': stream,
                      'midurlinfo': [
                        {
                          if (itemCode != null) 'result': itemCode,
                          if (returnedMid != null) 'songmid': returnedMid,
                          'purl': purl,
                          if (trial) 'freeTrialInfo': {'duration': 15},
                        },
                      ],
                    },
                  },
                }
              : {
                  'code': 0,
                  'req_0': {
                    'code': detailCode,
                    'data': {
                      'track_info': {
                        'id': 7,
                        'mid': detailMid,
                        'file': {'media_mid': 'fixture'},
                        if (pay != null) 'pay': {'pay_play': pay},
                      },
                    },
                  },
                };
          if (body.containsKey('req_1')) beforeReply?.call();
          handler.resolve(Response(data: response, requestOptions: options));
        },
      ),
    );
  }

  Future<ResolvedSource> resolve({
    bool enabled = true,
    AudioLevel level = AudioLevel.low,
  }) {
    final service = MultiSourceService(
      platformResolver: (_) => platform,
      engine: _NoScripts(),
      officialResolve: (song, candidate, token) {
        Future<String> request() =>
            platform.getSongUrl(song.id, quality: candidate.quality);
        return enabled
            ? api.withPublicStandardPlayback(token, request)
            : api.withCancellation(token, request);
      },
    );
    return service.resolve(
      const Song(
        id: 'test-mid',
        name: '公开标准测试曲',
        platform: PlatformType.qq,
        artists: [],
      ),
      SourceCandidate(
        id: 'official',
        name: 'QQ',
        quality: level,
        official: true,
      ),
      token,
    );
  }

  List<Map<String, dynamic>> get streamRequests =>
      requestBodies.where((body) => body.containsKey('req_1')).toList();
}

void main() {
  test('QQ 公开标准：资格详情请求中途取消，迟到免费结果不发取流或调度', () async {
    final fixture = _Fixture();
    final started = Completer<void>();
    final finish = Completer<void>();
    fixture.detailBarrier = () {
      started.complete();
      return finish.future;
    };
    final failure = expectLater(fixture.resolve(), throwsA(anything));
    await started.future;
    fixture.token.cancel();
    finish.complete();
    await failure;
    expect(
      fixture.requestBodies.single['req_0']['method'],
      'get_song_detail_yqq',
    );
    expect(fixture.streamRequests, isEmpty);
  });

  test('QQ 公开标准：冷曲两轮网络，热曲一轮额外资格复核仅限显式播放', () async {
    final fixture = _Fixture()
      ..purl = 'https://first.qqmusic.qq.com/${_Fixture.signed}';
    await fixture.resolve();
    expect(fixture.requestBodies, hasLength(2));
    await fixture.resolve();
    expect(fixture.requestBodies, hasLength(4));
    await fixture.resolve(enabled: false);
    expect(fixture.requestBodies, hasLength(5));
    expect(fixture.requestBodies.last.containsKey('req_0'), isFalse);
  });
  for (final mismatch in ['详情曲目不符', '详情状态失败', '取流曲目不符']) {
    test('QQ 公开标准：$mismatch 不把不同曲目资格借给请求', () async {
      final fixture = _Fixture();
      if (mismatch == '详情曲目不符') fixture.detailMid = 'other';
      if (mismatch == '详情状态失败') fixture.detailCode = 1;
      if (mismatch == '取流曲目不符') fixture.returnedMid = 'other';
      await expectLater(fixture.resolve(), throwsA(anything));
      expect(
        fixture.streamRequests.single.containsKey('req_0'),
        mismatch == '取流曲目不符',
      );
    });
  }
  test('QQ 公开标准：同曲后续官方详情缺证据或改收费，不沿用旧资格', () async {
    final fixture = _Fixture();
    await fixture.resolve();
    for (final pay in [null, 1]) {
      fixture.pay = pay;
      await expectLater(fixture.resolve(), throwsA(anything));
      expect(fixture.streamRequests.last.containsKey('req_0'), isFalse);
    }
  });
  for (final missing in ['批次', '模块']) {
    test('QQ 公开标准：缺少$missing状态不接受附带的 HTTPS 地址', () async {
      final fixture = _Fixture()
        ..purl = 'https://first.qqmusic.qq.com/${_Fixture.signed}';
      if (missing == '批次') fixture.batchCode = null;
      if (missing == '模块') fixture.streamCode = null;
      await expectLater(fixture.resolve(), throwsA(anything));
    });
  }
  for (final header in ['Cookie', 'Authorization', 'API会话']) {
    test('QQ 公开标准：$header 有值不启用匿名修复', () async {
      final fixture = _Fixture();
      if (header == 'API会话') {
        fixture.api.setCookie('test_only=1');
      } else {
        fixture.dio.options.headers[header] = 'test_only';
      }
      await expectLater(fixture.resolve(), throwsA(anything));
      expect(fixture.streamRequests.single.containsKey('req_0'), isFalse);
    });
  }
  for (final url in [
    'https://outside.example/M500fixture.mp3',
    'https://127.0.0.1/M500fixture.mp3',
    'https://first.qqmusic.qq.com:444/M500fixture.mp3',
    'https://first.qqmusic.qq.com:443/M500fixture.mp3',
    'https://user@first.qqmusic.qq.com/M500fixture.mp3',
    'https://first.qqmusic.qq.com/../M500fixture.mp3',
  ]) {
    test('QQ 公开标准：不交付越界的绝对地址 $url', () async {
      final fixture = _Fixture()..purl = url;
      await expectLater(fixture.resolve(), throwsA(anything));
    });
  }
  test('QQ 公开标准：同批官方调度，以 HTTPS 原样交付查询且不二次取流', () async {
    final fixture = _Fixture();
    final resolved = await fixture.resolve();
    expect(
      resolved.url.toString(),
      'https://first.qqmusic.qq.com/${_Fixture.signed}',
    );
    final batch = fixture.streamRequests.single;
    expect(batch['req_0']['method'], 'GetCdnDispatch');
    expect(batch['req_0']['param']['guid'], batch['req_1']['param']['guid']);
    expect(fixture.requestBodies, hasLength(2));
  });
  test('QQ 公开标准：有 HTTPS 调度时优先；不向外域或 IP 交付签名', () async {
    final fixture = _Fixture()
      ..dispatch = [
        'http://first.qqmusic.qq.com/',
        'https://cdn.example/',
        'https://127.0.0.1/',
        'https://second.qqmusic.qq.com/media/',
      ];
    expect(
      (await fixture.resolve()).url.toString(),
      'https://second.qqmusic.qq.com/media/${_Fixture.signed}',
    );
  });
  test('QQ 公开标准：原 HTTPS 资源与同源基址有效时保留', () async {
    final absolute = _Fixture()
      ..purl = 'https://stable.qqmusic.qq.com/${_Fixture.signed}';
    expect((await absolute.resolve()).url.toString(), absolute.purl);
    final original = _Fixture()..stream = ['https://stable.qqmusic.qq.com/'];
    expect(
      (await original.resolve()).url.toString(),
      'https://stable.qqmusic.qq.com/${_Fixture.signed}',
    );
  });
  test('QQ 公开标准：根相对路径保留原查询并遵守绝对路径语义', () async {
    final fixture = _Fixture()
      ..purl = '/${_Fixture.signed}'
      ..dispatch = ['https://second.qqmusic.qq.com/a/'];
    expect(
      (await fixture.resolve()).url.toString(),
      'https://second.qqmusic.qq.com/${_Fixture.signed}',
    );
  });
  for (final request in ['不启用', '其他档', '付费', '无付费元数据']) {
    test('QQ 公开标准：$request 不装配调度', () async {
      final fixture = _Fixture();
      if (request == '付费') fixture.pay = 1;
      if (request == '无付费元数据') fixture.pay = null;
      await expectLater(
        fixture.resolve(
          enabled: request != '不启用',
          level: request == '其他档' ? AudioLevel.high : AudioLevel.low,
        ),
        throwsA(anything),
      );
      expect(fixture.streamRequests.single.containsKey('req_0'), isFalse);
    });
  }
  for (final rejection in [
    '空地址',
    '试听',
    '拒绝',
    '无项目码',
    '模块错误',
    '调度错误',
    '无基址',
    '批次错误',
  ]) {
    test('QQ 公开标准：$rejection 不交付媒体', () async {
      final fixture = _Fixture();
      switch (rejection) {
        case '空地址':
          fixture.purl = '';
        case '试听':
          fixture.trial = true;
        case '拒绝':
          fixture.itemCode = 1;
        case '无项目码':
          fixture.itemCode = null;
        case '模块错误':
          fixture.streamCode = 1000;
        case '调度错误':
          fixture.dispatchCode = 1;
        case '无基址':
          fixture.dispatch = [];
        case '批次错误':
          fixture.batchCode = 1;
      }
      await expectLater(fixture.resolve(), throwsA(anything));
    });
  }
  for (final unsafe in [
    '//outside.example/M500fixture.mp3',
    '/../M500fixture.mp3',
    r'\outside.example\M500fixture.mp3',
    '/%2e%2e/M500fixture.mp3',
    '/%2foutside.example/M500fixture.mp3',
    'http://first.qqmusic.qq.com/M500fixture.mp3',
    'data:audio/x',
    '/M500fixture.mp3#other',
  ]) {
    test('QQ 公开标准：拒绝不安全的媒体引用 $unsafe', () async {
      final fixture = _Fixture()
        ..purl = unsafe
        ..stream = ['https://first.qqmusic.qq.com/'];
      await expectLater(fixture.resolve(), throwsA(anything));
    });
  }
  for (final unsafe in [
    'http://qqmusic.qq.com.evil.invalid/',
    'https://first.qqmusic.qq.com:444/',
    'http://127.0.0.1/',
    'http://user@first.qqmusic.qq.com/',
    'https://first.qqmusic.qq.com/?x=test',
    'ftp://first.qqmusic.qq.com/',
  ]) {
    test('QQ 公开标准：拒绝不可信调度基址 $unsafe', () async {
      final fixture = _Fixture()..dispatch = [unsafe];
      await expectLater(fixture.resolve(), throwsA(anything));
    });
  }
  test('QQ 公开标准：请求前取消不走网络，返回前取消不交付媒体', () async {
    final before = _Fixture()..token.cancel();
    await expectLater(before.resolve(), throwsA(anything));
    expect(before.requestBodies, isEmpty);
    final during = _Fixture();
    during.beforeReply = during.token.cancel;
    await expectLater(during.resolve(), throwsA(anything));
  });
}
