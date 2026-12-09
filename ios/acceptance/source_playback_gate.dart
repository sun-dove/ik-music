import 'dart:async';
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
  if (_mp42HasCompleteAudioTracks(bytes)) return 'm4a';
  return 'unknown';
}

// mp42 不能只凭品牌算音频；仅接受前缀内完整且全部为音频的轨道元数据。
bool _mp42HasCompleteAudioTracks(List<int> bytes) {
  final end = bytes.length < 8192 ? bytes.length : 8192;
  int uint32(int offset) =>
      (bytes[offset] << 24) |
      (bytes[offset + 1] << 16) |
      (bytes[offset + 2] << 8) |
      bytes[offset + 3];
  String token(int offset) =>
      String.fromCharCodes(bytes.sublist(offset, offset + 4));
  if (end < 20 || token(4) != 'ftyp' || token(8) != 'mp42') return false;
  final ftypSize = uint32(0);
  if (ftypSize < 20 || ftypSize > end || (ftypSize - 16) % 4 != 0) {
    return false;
  }
  var audioBrand = false;
  for (var offset = 16; offset < ftypSize; offset += 4) {
    audioBrand |= token(offset) == 'M4A ';
  }
  if (!audioBrand) return false;

  bool completeTracks(int start, int parentEnd, int depth) {
    var children = 0;
    for (var offset = start; offset < parentEnd;) {
      if (parentEnd - offset < 8) return false;
      final size = uint32(offset);
      if (size < 8 || size > parentEnd - offset) return false;
      final type = token(offset + 4);
      if (type == ['trak', 'mdia', 'hdlr'][depth]) {
        children++;
        if (depth < 2) {
          if (!completeTracks(offset + 8, offset + size, depth + 1)) {
            return false;
          }
        } else if (size < 32 ||
            uint32(offset + 8) != 0 ||
            token(offset + 16) != 'soun') {
          return false;
        }
      } else if (const ['moov', 'trak', 'mdia', 'hdlr'].contains(type)) {
        return false;
      }
      offset += size;
    }
    return depth == 0 ? children > 0 : children == 1;
  }

  var movie = false;
  for (var offset = ftypSize; offset < end;) {
    if (end - offset < 8) return false;
    final size = uint32(offset);
    final type = token(offset + 4);
    if (size < 8) return false;
    if (size > end - offset) {
      // 只读取媒体前缀，mdat 的载荷可继续；元数据不允许截断。
      return type == 'mdat' && movie;
    }
    if (type == 'moov') {
      if (movie || !completeTracks(offset + 8, offset + size, 0)) {
        return false;
      }
      movie = true;
    } else if (const ['ftyp', 'trak', 'mdia', 'hdlr'].contains(type)) {
      return false;
    }
    offset += size;
  }
  return movie;
}

/// 只记录固定容器标识；未知正文不保存原字节、文本或任意十六进制。
Map<String, Object?> sourcePlaybackMediaHeader(List<int> input) {
  final bytes = input.take(8192).toList();
  final result = <String, Object?>{
    'headerBytes': bytes.length,
    'container': sourcePlaybackAudioContainer(bytes),
  };
  int uint32(int offset) =>
      (bytes[offset] << 24) |
      (bytes[offset + 1] << 16) |
      (bytes[offset + 2] << 8) |
      bytes[offset + 3];
  String token(int offset) =>
      String.fromCharCodes(bytes.sublist(offset, offset + 4));
  if (bytes.length < 16 || token(4) != 'ftyp') return result;
  final size = uint32(0);
  if (size < 16 || size > bytes.length || (size - 16) % 4 != 0) return result;
  const brands = {
    'M4A ',
    'M4B ',
    'isom',
    'iso2',
    'iso3',
    'iso4',
    'iso5',
    'iso6',
    'iso8',
    'mp41',
    'mp42',
    'dash',
    'qt  ',
    'avc1',
    'MSNV',
    '3gp4',
    '3gp5',
    '3gp6',
  };
  final compatible = <String>{};
  var otherBrands = 0;
  for (var offset = 16; offset < size; offset += 4) {
    final brand = token(offset);
    if (brands.contains(brand)) {
      compatible.add(brand);
    } else {
      otherBrands++;
    }
  }
  var audioHandler = false, videoHandler = false;
  void scan(int start, int end, int depth) {
    for (var offset = start; offset + 8 <= end;) {
      final boxSize = uint32(offset);
      if (boxSize < 8) break;
      final type = token(offset + 4);
      final boxEnd = offset + boxSize;
      final availableEnd = boxEnd < end ? boxEnd : end;
      if (depth < 3 && type == ['moov', 'trak', 'mdia'][depth]) {
        scan(offset + 8, availableEnd, depth + 1);
      } else if (depth == 3 &&
          type == 'hdlr' &&
          boxSize >= 20 &&
          offset + 20 <= availableEnd) {
        audioHandler |= token(offset + 16) == 'soun';
        videoHandler |= token(offset + 16) == 'vide';
      }
      if (boxEnd > end) break;
      offset = boxEnd;
    }
  }

  scan(size, bytes.length, 0);
  result.addAll({
    'isoBmff': true,
    'majorBrand': brands.contains(token(8)) ? token(8) : 'other',
    'compatibleBrands': compatible.toList(),
    'otherCompatibleBrands': otherBrands,
    'audioHandlerInPrefix': audioHandler,
    'videoHandlerInPrefix': videoHandler,
  });
  return result;
}

/// 仅验收使用：探测阶段的 DNS/TLS 错误不能误称为音频解码失败。
String sourcePlaybackAudioErrorCode(String stage, Object error) {
  if (error is LxSourceException) return error.code;
  if (error is TimeoutException) return 'timeout';
  if (stage != 'mediaProbe') return 'audioBackend';
  final details = lxDiagnosticFailure(error);
  if (details['reason'] == 'non_public_dns') return 'mediaDnsPolicy';
  if (details['errorKind'] == 'socket' &&
      [11001, 11002].contains(details['osCode'])) {
    return 'mediaDns';
  }
  if (['tls', 'tlsHandshake'].contains(details['errorKind'])) return 'mediaTls';
  if (details['errorKind'] == 'socket') return 'mediaNetwork';
  if (error is DioException) {
    return switch (error.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout => 'timeout',
      DioExceptionType.badCertificate => 'mediaTls',
      DioExceptionType.badResponse => 'mediaHttp',
      DioExceptionType.cancel => 'mediaProbeCancelled',
      _ => 'mediaNetwork',
    };
  }
  return 'mediaProbe';
}

/// 每项异步操作保留独立诊断作用域，迟到事件不会误归给下一候选。
class SourcePlaybackDiagnostics {
  final _scope = Object();

  Future<T> capture<T>(
    List<Map<String, Object?>> events,
    Future<T> Function() operation,
  ) => runZoned(operation, zoneValues: {_scope: events});

  void record(String event, Map<String, Object?> fields) {
    final events = Zone.current[_scope] as List<Map<String, Object?>>?;
    if (events == null ||
        !const {
          'runtime.http.begin',
          'runtime.http.completed',
          'runtime.http.failed',
          'runtime.http.rejected',
          'metadata.completed',
          'metadata.failed',
          'media.probe.begin',
          'media.probe.response',
          'media.probe.failed',
        }.contains(event)) {
      return;
    }
    final safe = <String, Object?>{'event': event};
    final host = fields['host'];
    if (host is String && host.isNotEmpty && host.length <= 253) {
      safe['hostSha256'] = sha256
          .convert(utf8.encode(host.toLowerCase()))
          .toString();
    }
    const tokens = {
      'phase': {'initialize', 'musicUrl', 'mediaProbe'},
      'platform': {'tx', 'wy', 'kg'},
      'method': {'GET', 'POST', 'HEAD'},
      'errorKind': {
        'http',
        'source',
        'tlsHandshake',
        'tls',
        'socket',
        'timeout',
        'format',
        'unknown',
      },
      'reason': {
        'non_public_dns',
        'invalid_connection_uri',
        'https_required',
        'unsupported_request',
        'request_size',
        'response_size',
        'cancelled',
      },
    };
    for (final field in tokens.entries) {
      if (field.value.contains(fields[field.key])) {
        safe[field.key] = fields[field.key];
      }
    }
    if (DioExceptionType.values.any((e) => e.name == fields['dioType'])) {
      safe['dioType'] = fields['dioType'];
    }
    if (fields['errorCode'] case final String code
        when RegExp(r'^[a-zA-Z][a-zA-Z0-9_]{0,63}$').hasMatch(code)) {
      safe['errorCode'] = code;
    }
    for (final key in ['httpStatus', 'bytes', 'osCode', 'fieldCount']) {
      if (fields[key] is int) safe[key] = fields[key];
    }
    events.add(safe);
  }

  Future<Map<String, dynamic>> metadata(
    String platform,
    Future<Map<String, dynamic>> Function() load,
  ) async {
    try {
      final result = await load();
      record('metadata.completed', {
        'platform': platform,
        'fieldCount': result.length,
      });
      return result;
    } catch (error) {
      record('metadata.failed', {
        'platform': platform,
        ...lxDiagnosticFailure(error),
      });
      rethrow;
    }
  }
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
    this.mediaHeader = const {},
  });
  final String container;
  final int headerBytes,
      loadedDurationMs,
      positionAdvanceMs,
      pauseDriftMs,
      resumeAdvanceMs;
  final bool mediaIdentityMatched;
  final Map<String, Object?> mediaHeader;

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
    if (mediaHeader.isNotEmpty) 'mediaHeader': mediaHeader,
  };
}

class SourcePlaybackGate {
  const SourcePlaybackGate({
    required this.engine,
    required this.playAudio,
    this.diagnostics,
  });
  final LxSourceEngine engine;
  final SourcePlaybackDiagnostics? diagnostics;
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
          final initializationDiagnostics = <Map<String, Object?>>[];
          if (diagnostics != null) {
            result['initializationDiagnostics'] = initializationDiagnostics;
          }
          final declared =
              await (diagnostics?.capture(
                    initializationDiagnostics,
                    () => engine.inspect(script, cancelToken: token),
                  ) ??
                  engine.inspect(script, cancelToken: token));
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
    final events = <Map<String, Object?>>[];
    final result =
        await (diagnostics?.capture(
              events,
              () => _sampleResult(source, config, sample, quality),
            ) ??
            _sampleResult(source, config, sample, quality));
    if (diagnostics != null) result['diagnostics'] = events;
    return result;
  }

  Future<Map<String, Object?>> _sampleResult(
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
