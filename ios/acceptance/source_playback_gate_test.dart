import 'dart:convert';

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
}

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
}) => SourcePlaybackPlan.fromJson({
  'schemaVersion': 1,
  'runId': 'fixture',
  'expectedSourceHashes': hashes,
  'songs': [
    _song('tx', 'tx-1'),
    if (extraQq) _song('tx', 'tx-2'),
    if (!qqOnly) _song('wy', 'wy-1'),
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

  @override
  Future<Map<String, List<String>>> inspect(
    String script, {
    CancelToken? cancelToken,
  }) async {
    inspections++;
    return {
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
    if (request.song.id == failSample) {
      throw const LxSourceException(
        'sourceUnavailable',
        'https://secret.example/?token=hidden',
      );
    }
    return 'https://secret.example/audio.flac?token=hidden';
  }
}
