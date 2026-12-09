import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:mconnect/models/album.dart';
import 'package:mconnect/models/artist.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/custom_source/custom_source_models.dart';
import 'package:mconnect/video_app/lx_source/lx_diagnostics.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';

/// 正式验收的数据契约；不读写应用设置，不接入自动换源或官方回退。
class SourcePlaybackCandidate {
  const SourcePlaybackCandidate({
    required this.sourceKey,
    required this.name,
    required this.version,
    required this.rawSha256,
    required this.readScript,
    this.policyBlock,
  });

  final String sourceKey, name, version, rawSha256;
  final String? policyBlock;
  final Future<String> Function() readScript;
}

class SourcePlaybackSample {
  const SourcePlaybackSample(this.sampleId, this.platform, this.song);

  final String sampleId, platform;
  final Song song;

  factory SourcePlaybackSample.fromJson(Map<String, dynamic> json) {
    final sampleId = json['sampleId'];
    final platform = json['platform'];
    final id = json['id'];
    final name = json['name'];
    final durationMs = json['durationMs'];
    final artists = json['artists'];
    if (sampleId is! String ||
        !_identifier.hasMatch(sampleId) ||
        !const ['tx', 'wy', 'kg'].contains(platform) ||
        id is! String ||
        id.isEmpty ||
        id.length > 128 ||
        name is! String ||
        name.isEmpty ||
        name.length > 300 ||
        durationMs is! int ||
        durationMs <= 0 ||
        durationMs > 86400000 ||
        artists is! List ||
        artists.isEmpty ||
        artists.any(
          (e) =>
              e is! Map ||
              e['name'] is! String ||
              (e['name'] as String).isEmpty ||
              e['id'] is! String,
        )) {
      throw const FormatException('歌曲验收样本不完整');
    }
    return SourcePlaybackSample(
      sampleId,
      platform as String,
      Song(
        id: id,
        platform: switch (platform) {
          'tx' => PlatformType.qq,
          'wy' => PlatformType.netease,
          _ => PlatformType.kugou,
        },
        name: name,
        artists: [
          for (final e in artists)
            Artist(id: e['id'] as String, name: e['name'] as String),
        ],
        duration: Duration(milliseconds: durationMs),
        albumId: json['albumId'] as String?,
        album: json['albumName'] == null
            ? null
            : Album(
                id: json['albumId'] as String? ?? '',
                name: json['albumName'] as String,
              ),
      ),
    );
  }
}

final _identifier = RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._-]{0,95}$');
final _rawHash = RegExp(r'^[0-9a-f]{64}$');

/// 有限字节签名只识别容器；它不是 PCM 帧或实际听感证明。
String sourcePlaybackAudioContainer(List<int> bytes) {
  bool at(String text, [int offset = 0]) =>
      bytes.length >= offset + text.length &&
      List.generate(
        text.length,
        (i) => bytes[offset + i] == text.codeUnitAt(i),
      ).every((e) => e);
  if (at('fLaC')) return 'flac';
  if (at('RIFF') && at('WAVE', 8)) return 'wav';
  if (at('ID3') && bytes.length > 10 && bytes[3] >= 2 && bytes[3] <= 4) {
    return 'mpeg_audio';
  }
  if (bytes.length > 4 && bytes[0] == 0xff && (bytes[1] & 0xe0) == 0xe0) {
    return (bytes[1] & 0xf6) == 0xf0 ? 'aac_adts' : 'mpeg_audio';
  }
  if (at('OggS')) {
    final text = latin1.decode(bytes);
    if (text.contains('OpusHead')) return 'ogg_opus';
    if (text.contains('vorbis')) return 'ogg_vorbis';
    if (text.contains('fLaC')) return 'ogg_flac';
  }
  if (at('ftyp', 4) && (at('M4A ', 8) || at('M4B ', 8))) return 'm4a';
  return 'unknown';
}

class SourcePlaybackPlan {
  const SourcePlaybackPlan(this.runId, this.expectedSourceHashes, this.samples);

  final String runId;
  final Set<String> expectedSourceHashes;
  final List<SourcePlaybackSample> samples;

  factory SourcePlaybackPlan.fromJson(Map<String, dynamic> json) {
    final runId = json['runId'];
    final hashes = json['expectedSourceHashes'];
    final songs = json['songs'];
    if (json['schemaVersion'] != 1 ||
        runId is! String ||
        !_identifier.hasMatch(runId) ||
        hashes is! List ||
        hashes.isEmpty ||
        hashes.any((e) => e is! String || !_rawHash.hasMatch(e)) ||
        hashes.toSet().length != hashes.length ||
        songs is! List ||
        songs.isEmpty) {
      throw const FormatException('音源验收清单不完整');
    }
    final samples = [
      for (final song in songs)
        SourcePlaybackSample.fromJson(Map<String, dynamic>.from(song as Map)),
    ];
    if (samples.map((e) => e.sampleId).toSet().length != samples.length) {
      throw const FormatException('歌曲验收样本身份重复');
    }
    return SourcePlaybackPlan(runId, hashes.cast<String>().toSet(), samples);
  }
}

class SourcePlaybackAudioFailure implements Exception {
  const SourcePlaybackAudioFailure(
    this.stage,
    this.code, {
    this.evidence = const {},
  });
  final String stage, code;
  final Map<String, Object?> evidence;
}

class SourcePlaybackEvidence {
  const SourcePlaybackEvidence({
    required this.container,
    required this.headerBytes,
    required this.loadedDurationMs,
    required this.positionAdvanceMs,
    required this.pauseDriftMs,
    required this.resumeAdvanceMs,
    required this.mediaIdentityMatched,
  });
  final String container;
  final int headerBytes,
      loadedDurationMs,
      positionAdvanceMs,
      pauseDriftMs,
      resumeAdvanceMs;
  final bool mediaIdentityMatched;

  bool get transportPassed =>
      mediaIdentityMatched &&
      container != 'unknown' &&
      headerBytes > 0 &&
      loadedDurationMs > 0 &&
      positionAdvanceMs >= 1200 &&
      pauseDriftMs <= 250 &&
      resumeAdvanceMs >= 1200;

  Map<String, Object?> toJson() => {
    'mediaProbe': 'passed',
    'container': container,
    'headerBytes': headerBytes,
    'audioLoad': 'passed',
    'loadedDurationMs': loadedDurationMs,
    'mediaIdentityMatched': mediaIdentityMatched,
    'positionAdvanceMs': positionAdvanceMs,
    'pauseDriftMs': pauseDriftMs,
    'resumeAdvanceMs': resumeAdvanceMs,
    'decoderEvidence': 'container_signature_and_native_ready_duration',
    'nativePcmEvidence': 'unknown',
    'humanListening': 'unknown',
    'transportPassed': transportPassed,
  };
}

class SourcePlaybackGate {
  const SourcePlaybackGate({required this.engine, required this.playAudio});
  final LxSourceEngine engine;
  final Future<SourcePlaybackEvidence> Function(Uri, SourcePlaybackSample)
  playAudio;

  Future<List<Map<String, Object?>>> run({
    required List<SourcePlaybackCandidate> candidates,
    required SourcePlaybackPlan plan,
    void Function(Map<String, Object?>)? onEntry,
    void Function(String sourceKey, String stage)? onStage,
  }) async {
    final hashes = candidates.map((e) => e.rawSha256).toSet();
    if (candidates.isEmpty ||
        hashes.length != candidates.length ||
        candidates.map((e) => e.sourceKey).toSet().length !=
            candidates.length ||
        candidates.any(
          (e) =>
              !RegExp(r'^bundled:[a-zA-Z0-9][a-zA-Z0-9._-]{0,95}$')
                  .hasMatch(e.sourceKey) ||
              !_rawHash.hasMatch(e.rawSha256),
        ) ||
        hashes.length != plan.expectedSourceHashes.length ||
        !hashes.containsAll(plan.expectedSourceHashes)) {
      throw const FormatException('候选集合与验收清单不一致');
    }
    final results = <Map<String, Object?>>[];
    for (final source in candidates) {
      final samples = <Map<String, Object?>>[];
      final result = <String, Object?>{
        'sourceKey': source.sourceKey,
        'rawSha256': source.rawSha256,
        'integrity': 'notRun',
        'initialization': 'notRun',
        'samples': samples,
        'transportPassed': false,
      };
      var phase = 'integrity';
      final token = CancelToken();
      try {
        onStage?.call(source.sourceKey, phase);
        final raw = await source.readScript();
        result['integrity'] = 'passed';
        if (source.policyBlock != null) {
          result['initialization'] = 'blocked';
          result['errorCode'] = source.policyBlock;
        } else {
          // 与现有固定目录导入器保持一致，只兼容一个开头 BOM。
          final script = raw.replaceFirst(RegExp('^\uFEFF'), '');
          phase = 'initialization';
          onStage?.call(source.sourceKey, phase);
          final declared = await engine.inspect(script, cancelToken: token);
          if (!declared.values.any((e) => e.isNotEmpty)) {
            throw const LxSourceException('platform', '没有应用支持的平台');
          }
          result['initialization'] = 'passed';
          result['declaredPlatforms'] = declared;
          final config = LxSourceConfig(
            name: source.name,
            version: source.version,
            origin: Uri(scheme: 'asset', path: source.sourceKey),
            script: script,
            sha256: sha256.convert(utf8.encode(script)).toString(),
            sources: declared,
            enabled: true,
          );
          for (final platform in ['tx', 'wy', 'kg']) {
            if (!declared.containsKey(platform)) continue;
            final quality = [
              '128k',
              '320k',
              'flac',
              'flac24bit',
            ].where(declared[platform]!.contains).firstOrNull;
            final selected = plan.samples
                .where((e) => e.platform == platform)
                .toList();
            if (quality == null || selected.isEmpty) {
              samples.add({
                'platform': platform,
                'resolution': 'notRun',
                'errorCode': quality == null
                    ? 'qualityUnavailable'
                    : 'sampleMissing',
                'transportPassed': false,
              });
              continue;
            }
            for (final sample in selected) {
              onStage?.call(source.sourceKey, '$platform/${sample.sampleId}');
              samples.add(await _sample(source, config, sample, quality));
            }
          }
          result['transportPassed'] =
              samples.isNotEmpty &&
              samples.every((e) => e['transportPassed'] == true);
        }
      } catch (error) {
        result[phase] = 'failed';
        result['failedStage'] = phase;
        result.addAll(lxDiagnosticFailure(error));
      } finally {
        token.cancel();
      }
      results.add(result);
      onEntry?.call(result);
    }
    return results;
  }

  Future<Map<String, Object?>> _sample(
    SourcePlaybackCandidate source,
    LxSourceConfig config,
    SourcePlaybackSample sample,
    String quality,
  ) async {
    final result = <String, Object?>{
      'sampleId': sample.sampleId,
      'platform': sample.platform,
      'quality': quality,
      'requestedSourceKey': source.sourceKey,
      'actualSourceKey': null,
      'fallbackUsed': false,
      'resolution': 'notRun',
      'audioLoad': 'notRun',
      'nativePcmEvidence': 'unknown',
      'humanListening': 'unknown',
      'transportPassed': false,
    };
    var phase = 'resolution';
    final token = CancelToken();
    try {
      final resolved = await engine.resolve(
        config,
        CustomSourceRequest(
          requestId: '${source.sourceKey}:${sample.sampleId}',
          platform: sample.song.platform,
          song: sample.song,
          quality: switch (quality) {
            '128k' => AudioLevel.low,
            '320k' => AudioLevel.high,
            'flac' => AudioLevel.lossless,
            _ => AudioLevel.hires,
          },
          purpose: CustomSourcePurpose.play,
        ),
        cancelToken: token,
      );
      final uri = Uri.tryParse(resolved);
      if (uri == null ||
          uri.scheme != 'https' ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty ||
          uri.hasFragment) {
        throw const LxSourceException('mediaHttpsRequired', '媒体地址不符合验收边界');
      }
      result['resolution'] = 'passed';
      result['actualSourceKey'] = source.sourceKey;
      phase = 'audio';
      result.addAll((await playAudio(uri, sample)).toJson());
    } on SourcePlaybackAudioFailure catch (error) {
      result.addAll(error.evidence);
      result['failedStage'] = error.stage;
      result['errorCode'] = error.code;
    } catch (error) {
      result['failedStage'] = phase;
      result.addAll(lxDiagnosticFailure(error));
    } finally {
      token.cancel();
    }
    return result;
  }
}
