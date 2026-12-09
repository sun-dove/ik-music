import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/video_app/custom_source/custom_source_models.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';

import 'source_playback_gate.dart';

const _hash =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _otherHash =
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

void main() {
  test('网页、错误 JSON、未知容器不能被 MIME 或扩展名冒算音频', () {
    expect(
      sourcePlaybackAudioContainer(utf8.encode('<html>audio.mp3</html>')),
      'unknown',
    );
    expect(
      sourcePlaybackAudioContainer(utf8.encode('{"type":"audio/flac"}')),
      'unknown',
    );
    expect(sourcePlaybackAudioContainer(utf8.encode('fLaC')), 'flac');
    expect(
      sourcePlaybackAudioContainer([0xff, 0xfb, 0x90, 0, 0]),
      'mpeg_audio',
    );
  });

  test('Android diag2 的 mp42/M4A 音轨诊断派生样例识别为音频', () {
    final audio = _mp42Audio();
    final header = sourcePlaybackMediaHeader(audio);
    expect(header['majorBrand'], 'mp42');
    expect(header['compatibleBrands'], ['M4A ', 'mp42', 'isom']);
    expect(header['audioHandlerInPrefix'], isTrue);
    expect(header['videoHandlerInPrefix'], isFalse);
    expect(sourcePlaybackAudioContainer(audio), 'm4a');
    expect(header['container'], 'm4a');
  });

  test('mp42 必须有 M4A 兼容品牌及完整音频轨道，不能误收视频', () {
    for (final handlers in [
      <String>[],
      ['vide'],
      ['soun', 'vide'],
      ['soun', 'text'],
    ]) {
      expect(
        sourcePlaybackAudioContainer(_mp42Audio(handlers: handlers)),
        'unknown',
        reason: '轨道类型 $handlers',
      );
    }
    final missingBrand = _mp42Audio();
    missingBrand.setRange(16, 20, ascii.encode('isom'));
    expect(sourcePlaybackAudioContainer(missingBrand), 'unknown');
    final wrongMajor = _mp42Audio();
    wrongMajor.setRange(8, 12, ascii.encode('isom'));
    expect(sourcePlaybackAudioContainer(wrongMajor), 'unknown');
    expect(
      sourcePlaybackAudioContainer(_mp42Audio(handlers: ['soun', 'soun'])),
      'm4a',
    );
  });

  test('mp42 截断或损坏元数据的全部前缀拒绝，音轨字样不能伪造结构', () {
    final audio = _mp42Audio();
    for (var length = 0; length < audio.length; length++) {
      expect(
        sourcePlaybackAudioContainer(audio.sublist(0, length)),
        'unknown',
        reason: '截断位置 $length/${audio.length}',
      );
    }
    for (final offset in [0, 28, 36, 44, 52]) {
      for (final size in [0, 1, 7, 0x7fffffff]) {
        final damaged = [...audio];
        damaged.setRange(offset, offset + 4, _uint32(size));
        expect(
          sourcePlaybackAudioContainer(damaged),
          'unknown',
          reason: '损坏盒长 $offset/$size',
        );
      }
    }
    final fake = [
      ...audio.take(28),
      ..._box('free', ascii.encode('moovtrakmdiahdlrsoun')),
    ];
    expect(sourcePlaybackAudioContainer(fake), 'unknown');
    final duplicateHandler = [
      ...audio.take(28),
      ..._box(
        'moov',
        _box('trak', _box('mdia', [...audio.skip(52), ...audio.skip(52)])),
      ),
    ];
    expect(sourcePlaybackAudioContainer(duplicateHandler), 'unknown');
  });

  test('mp42 仅媒体载荷允许超出前缀，后续轨道和8192字节边界仍检查', () {
    final audio = _mp42Audio();
    final mediaPrefix = [..._uint32(100000), ...ascii.encode('mdat'), 0, 0];
    expect(sourcePlaybackAudioContainer([...audio, ...mediaPrefix]), 'm4a');
    expect(
      sourcePlaybackAudioContainer([
        ...audio.take(28),
        ...mediaPrefix,
        ...audio.skip(28),
      ]),
      'unknown',
    );
    expect(
      sourcePlaybackAudioContainer([...audio, ...audio.skip(28)]),
      'unknown',
    );
    expect(sourcePlaybackAudioContainer([...audio, 0]), 'unknown');
    final padded = [
      ...audio.take(28),
      ..._box('free', List.filled(8192 - audio.length - 8, 0)),
      ...audio.skip(28),
    ];
    expect(padded.length, 8192);
    expect(sourcePlaybackAudioContainer(padded), 'm4a');
    padded.insertAll(28, _box('free', []));
    expect(sourcePlaybackAudioContainer(padded), 'unknown');
    for (final brand in ['M4A ', 'M4B ']) {
      expect(
        sourcePlaybackAudioContainer(
          _box('ftyp', [...ascii.encode(brand), ...List.filled(4, 0)]),
        ),
        'm4a',
      );
    }
  });

  test('Windows 媒体探测 DNS 11001 保留真实类别，不误记音频加载失败', () {
    final error = DioException(
      requestOptions: RequestOptions(
        path: 'https://secret.example/?token=private',
      ),
      type: DioExceptionType.connectionError,
      error: const SocketException('含私人地址的错误', osError: OSError('DNS', 11001)),
    );
    expect(sourcePlaybackAudioErrorCode('mediaProbe', error), 'mediaDns');
    expect(sourcePlaybackAudioErrorCode('audioLoad', error), 'audioBackend');
    expect(
      sourcePlaybackAudioErrorCode('mediaProbe', const HandshakeException()),
      'mediaTls',
    );
  });

  test('未知媒体只留必要标识，ISO BMFF 音轨线索不自动放宽容器通过条件', () {
    final body = utf8.encode('<html>credential=private-user-value</html>');
    expect(sourcePlaybackMediaHeader(body), {
      'headerBytes': body.length,
      'container': 'unknown',
    });
    final audio = [
      ..._box('ftyp', [
        ...ascii.encode('isom'),
        0,
        0,
        0,
        0,
        ...ascii.encode('mp42'),
      ]),
      ..._box(
        'moov',
        _box(
          'trak',
          _box(
            'mdia',
            _box('hdlr', [...List.filled(8, 0), ...ascii.encode('soun')]),
          ),
        ),
      ),
    ];
    final evidence = sourcePlaybackMediaHeader(audio);
    expect(evidence['majorBrand'], 'isom');
    expect(evidence['compatibleBrands'], ['mp42']);
    expect(evidence['audioHandlerInPrefix'], isTrue);
    expect(evidence['videoHandlerInPrefix'], isFalse);
    expect(evidence['container'], 'unknown');
    expect(sourcePlaybackAudioContainer(audio), 'unknown');
    final unknown = sourcePlaybackMediaHeader(
      _box('ftyp', [
        ...ascii.encode('user'),
        0,
        0,
        0,
        0,
        ...ascii.encode('pass'),
      ]),
    );
    expect(unknown['majorBrand'], 'other');
    expect(unknown['otherCompatibleBrands'], 1);
    expect(jsonEncode(unknown), isNot(contains('pass')));
    expect(jsonEncode(unknown), isNot(contains('user')));
    expect(
      sourcePlaybackMediaHeader(List.filled(9000, 65))['headerBytes'],
      8192,
    );
  });

  test('网络诊断保留 DNS 类别与域名摘要，过滤请求、正文和凭据', () async {
    final diagnostics = SourcePlaybackDiagnostics();
    final events = <Map<String, Object?>>[];
    await diagnostics.capture(events, () async {
      diagnostics.record('runtime.http.failed', {
        'host': 'secret.example',
        'phase': 'musicUrl',
        'errorCode': 'network',
        'reason': 'non_public_dns',
        'dioType': 'connectionError',
        'errorKind': 'source',
        'url': 'https://secret.example/?token=private',
        'headers': {'Authorization': 'private'},
        'body': 'private',
        'requestId': 'private',
        'message': 'private',
      });
      await diagnostics.metadata('tx', () async => {'songId': 'private'});
    });
    expect(events.first['reason'], 'non_public_dns');
    expect(events.first['hostSha256'], matches(RegExp(r'^[a-f0-9]{64}$')));
    expect(events.last, {
      'event': 'metadata.completed',
      'platform': 'tx',
      'fieldCount': 1,
    });
    final encoded = jsonEncode(events);
    for (final forbidden in [
      'secret.example',
      'private',
      'token=',
      'Authorization',
      'songId',
    ]) {
      expect(encoded, isNot(contains(forbidden)));
    }
  });

  test('前一项迟到网络错误仍归原作用域，元数据错误不被诊断吞掉', () async {
    final diagnostics = SourcePlaybackDiagnostics();
    final first = <Map<String, Object?>>[], second = <Map<String, Object?>>[];
    final release = Completer<void>();
    late Future<void> delayed;
    await diagnostics.capture(first, () async {
      delayed = release.future.then(
        (_) =>
            diagnostics.record('runtime.http.failed', {'errorKind': 'socket'}),
      );
    });
    await diagnostics.capture(second, () async {
      release.complete();
      await delayed;
      await expectLater(
        diagnostics.metadata(
          'kg',
          () async => throw const SocketException('private'),
        ),
        throwsA(isA<SocketException>()),
      );
    });
    expect(first.single['event'], 'runtime.http.failed');
    expect(second.single['event'], 'metadata.failed');
    expect(second.single['platform'], 'kg');
  });

  test('候选集合不全时不得执行任何脚本，也不能出完整通过报告', () async {
    final engine = _Engine();
    final gate = SourcePlaybackGate(engine: engine, playAudio: _played);
    await expectLater(
      gate.run(
        candidates: [_candidate()],
        plan: _plan(hashes: [_otherHash]),
      ),
      throwsA(isA<FormatException>()),
    );
    expect(engine.inspections, 0);
    expect(engine.requests, isEmpty);
  });

  test('每个声明平台的全部样本均直接调用同一个候选，失败不回退', () async {
    final engine = _Engine()..failSample = 'wy-1';
    final gate = SourcePlaybackGate(engine: engine, playAudio: _played);
    final report = await gate.run(
      candidates: [_candidate()],
      plan: _plan(extraQq: true),
    );
    expect(engine.requests.map((e) => e.song.id), ['tx-1', 'tx-2', 'wy-1']);
    expect(engine.configs.map((e) => e.script).toSet(), {'// fixture'});
    expect(report.single['transportPassed'], isFalse);
    expect((report.single['samples'] as List).length, 3);
    final encoded = jsonEncode(report);
    expect(encoded, isNot(contains('secret.example')));
    expect(encoded, isNot(contains('token=')));
    expect(encoded, isNot(contains('// fixture')));
    expect(encoded, contains('sourceUnavailable'));
  });

  test('声明平台没有样本时明确报告缺失，不能按已有样本冒算通过', () async {
    final gate = SourcePlaybackGate(engine: _Engine(), playAudio: _played);
    final report = await gate.run(
      candidates: [_candidate()],
      plan: _plan(qqOnly: true),
    );
    final samples = report.single['samples'] as List;
    expect(samples.length, 2);
    expect((samples.last as Map)['errorCode'], 'sampleMissing');
    expect(report.single['transportPassed'], isFalse);
  });

  test('一项完整性失败仍逐项报告后续候选，不静默截断', () async {
    final gate = SourcePlaybackGate(engine: _Engine(), playAudio: _played);
    final report = await gate.run(
      candidates: [
        _candidate(read: () async => throw const FormatException('完整性失败')),
        SourcePlaybackCandidate(
          sourceKey: 'bundled:second',
          name: '第二项',
          version: '1',
          rawSha256: _otherHash,
          readScript: () async => '// fixture',
        ),
      ],
      plan: _plan(hashes: [_hash, _otherHash]),
    );
    expect(report.length, 2);
    expect(report.first['integrity'], 'failed');
    expect(report.last['transportPassed'], isTrue);
  });

  test('目录限制先校验完整性再记录，不得因换成包内入口执行脚本', () async {
    var reads = 0;
    final engine = _Engine();
    final gate = SourcePlaybackGate(engine: engine, playAudio: _played);
    final report = await gate.run(
      candidates: [
        _candidate(
          block: 'catalogMetadataOnly',
          read: () async {
            reads++;
            return '// fixture';
          },
        ),
      ],
      plan: _plan(),
    );
    expect(reads, 1);
    expect(engine.inspections, 0);
    expect(report.single['integrity'], 'passed');
    expect(report.single['initialization'], 'blocked');
    expect(report.single['transportPassed'], isFalse);
  });

  test('播放证据不自动变成 PCM 或人工听感证据', () async {
    final gate = SourcePlaybackGate(engine: _Engine(), playAudio: _played);
    final report = await gate.run(candidates: [_candidate()], plan: _plan());
    expect(report.single['transportPassed'], isTrue);
    for (final sample in report.single['samples'] as List) {
      expect((sample as Map)['nativePcmEvidence'], 'unknown');
      expect(sample['humanListening'], 'unknown');
      expect(sample['fallbackUsed'], isFalse);
      expect(sample['actualSourceKey'], 'bundled:fixture');
    }
  });

  test('诊断开启后完整 24 候选及 53 声明平台样本均保留且隔离', () async {
    final diagnostics = SourcePlaybackDiagnostics();
    final engine = _Engine()..diagnostics = diagnostics;
    final hashes = [
      for (var i = 1; i <= 24; i++) i.toRadixString(16).padLeft(64, '0'),
    ];
    final candidates = <SourcePlaybackCandidate>[];
    for (var i = 0; i < 24; i++) {
      final script = '// fixture-$i';
      engine.declarations[script] = {
        if (i != 0) 'tx': ['128k'],
        'wy': ['128k'],
        if (i > 2) 'kg': ['128k'],
      };
      candidates.add(
        SourcePlaybackCandidate(
          sourceKey: 'bundled:fixture-$i',
          name: '样例$i',
          version: '1',
          rawSha256: hashes[i],
          readScript: () async => script,
          policyBlock: i >= 19 ? 'catalogPolicyBlocked' : null,
        ),
      );
    }
    final gate = SourcePlaybackGate(
      engine: engine,
      playAudio: _played,
      diagnostics: diagnostics,
    );
    final report = await gate.run(
      candidates: candidates,
      plan: _plan(hashes: hashes, includeKugou: true),
    );
    expect(report.length, 24);
    expect(engine.inspections, 19);
    expect(engine.requests.length, 53);
    expect(report.expand((e) => e['samples'] as List).length, 53);
    for (final entry in report.take(19)) {
      expect((entry['initializationDiagnostics'] as List).length, 1);
      for (final sample in entry['samples'] as List) {
        expect((sample['diagnostics'] as List).length, 1);
        expect(sample['transportPassed'], isTrue);
        expect(sample['humanListening'], 'unknown');
      }
    }
    expect(
      report.skip(19).every((e) => e['initialization'] == 'blocked'),
      isTrue,
    );
  });
}

List<int> _box(String type, List<int> payload) {
  final length = payload.length + 8;
  return [..._uint32(length), ...ascii.encode(type), ...payload];
}

List<int> _uint32(int value) => [
  value >> 24 & 255,
  value >> 16 & 255,
  value >> 8 & 255,
  value & 255,
];

List<int> _mp42Audio({List<String> handlers = const ['soun']}) => [
  ..._box('ftyp', [
    ...ascii.encode('mp42'),
    ...List.filled(4, 0),
    ...ascii.encode('M4A mp42isom'),
  ]),
  ..._box('moov', [
    for (final handler in handlers)
      ..._box(
        'trak',
        _box(
          'mdia',
          _box('hdlr', [
            ...List.filled(8, 0),
            ...ascii.encode(handler),
            ...List.filled(12, 0),
          ]),
        ),
      ),
  ]),
];

SourcePlaybackCandidate _candidate({
  String? block,
  Future<String> Function()? read,
}) => SourcePlaybackCandidate(
  sourceKey: 'bundled:fixture',
  name: '正式验收样例',
  version: '1',
  rawSha256: _hash,
  policyBlock: block,
  readScript: read ?? () async => '// fixture',
);

SourcePlaybackPlan _plan({
  List<String> hashes = const [_hash],
  bool extraQq = false,
  bool qqOnly = false,
  bool includeKugou = false,
}) => SourcePlaybackPlan.fromJson({
  'schemaVersion': 1,
  'runId': 'fixture',
  'expectedSourceHashes': hashes,
  'songs': [
    _song('tx', 'tx-1'),
    if (extraQq) _song('tx', 'tx-2'),
    if (!qqOnly) _song('wy', 'wy-1'),
    if (includeKugou) _song('kg', 'kg-1'),
  ],
});

Map<String, Object> _song(String platform, String id) => {
  'sampleId': id,
  'platform': platform,
  'id': id,
  'name': '样例歌曲',
  'artists': [
    {'id': '', 'name': '样例歌手'},
  ],
  'durationMs': 120000,
};

Future<SourcePlaybackEvidence> _played(
  Uri uri,
  SourcePlaybackSample sample,
) async => const SourcePlaybackEvidence(
  container: 'flac',
  headerBytes: 4096,
  loadedDurationMs: 120000,
  positionAdvanceMs: 1500,
  pauseDriftMs: 0,
  resumeAdvanceMs: 1500,
  mediaIdentityMatched: true,
);

class _Engine implements LxSourceEngine {
  int inspections = 0;
  String? failSample;
  final requests = <CustomSourceRequest>[];
  final configs = <LxSourceConfig>[];
  SourcePlaybackDiagnostics? diagnostics;
  final declarations = <String, Map<String, List<String>>>{};

  @override
  Future<Map<String, List<String>>> inspect(
    String script, {
    CancelToken? cancelToken,
  }) async {
    inspections++;
    diagnostics?.record('runtime.http.begin', {'phase': 'initialize'});
    return declarations[script] ??
        {
          'tx': ['128k'],
          'wy': ['320k'],
        };
  }

  @override
  Future<String> resolve(
    LxSourceConfig config,
    CustomSourceRequest request, {
    CancelToken? cancelToken,
  }) async {
    configs.add(config);
    requests.add(request);
    diagnostics?.record('runtime.http.begin', {'phase': 'musicUrl'});
    if (request.song.id == failSample) {
      throw const LxSourceException(
        'sourceUnavailable',
        'https://secret.example/?token=hidden',
      );
    }
    return 'https://secret.example/audio.flac?token=hidden';
  }
}
