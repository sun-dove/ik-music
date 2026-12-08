import '../../l10n/expanded_strings.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';

import '../../l10n/source_strings.dart';
import '../../l10n/video_strings.dart';
import '../../models/platform_type.dart';
import '../custom_source/custom_source_models.dart';
import 'lx_bootstrap_v2.dart';
import 'lx_bootstrap_v3.dart';
import 'lx_diagnostics.dart';
import 'lx_http.dart';
import 'lx_runtime.dart';
import 'lx_source.dart';

String lxPlatformV3(PlatformType platform) =>
    platform == PlatformType.kugou ? 'kg' : lxPlatform(platform);

/// 悦音独立入口的扩展协议；旧运行时及其调用方保留原行为。
class LxSourceRuntimeV3 implements LxSourceEngine {
  LxSourceRuntimeV3({
    LxSandbox? sandbox,
    Dio? dio,
    this.vendors,
    this.qqInfo,
    this.qqInfoCancellable,
    this.kugouInfo,
    this.environment = 'mobile',
    this.timeout = const Duration(seconds: 15),
  }) : sandbox = sandbox ?? const MethodChannelLxSandbox(),
       dio = dio ?? createLxDio();

  final LxSandbox sandbox;
  final Dio dio;
  final String? vendors;
  final String environment;
  final Duration timeout;
  final Future<Map<String, dynamic>> Function(String)? qqInfo;
  final Future<Map<String, dynamic>> Function(String, CancelToken)?
  qqInfoCancellable;
  final Future<Map<String, dynamic>> Function(String, CancelToken)? kugouInfo;
  static Future<String>? _assets;
  static int _serial = 0;
  static int _timingSerial = 0;
  static final _random = Random.secure();
  bool _classifyPlaybackHttp = false;
  void Function(String, Map<String, Object?>)? _playbackTiming;
  LxDiagnosticSink? _networkDiagnostics;

  void enablePlaybackHttpClassification() => _classifyPlaybackHttp = true;

  void enableNetworkDiagnostics(LxDiagnosticSink callback) =>
      _networkDiagnostics = callback;

  void enablePlaybackTiming(
    void Function(String stage, Map<String, Object?> fields) callback,
  ) => _playbackTiming = callback;

  Future<String> _vendors() => vendors != null
      ? Future.value(vendors!)
      : _assets ??= Future.wait([
          rootBundle.loadString('assets/lx-runtime/forge-1.3.1.min.js'),
          rootBundle.loadString('assets/lx-runtime/pako-2.1.0.min.js'),
        ]).then((values) => values.join('\n'));

  @override
  Future<Map<String, List<String>>> inspect(
    String script, {
    CancelToken? cancelToken,
  }) async => _sources(await _run(script, cancelToken: cancelToken));

  Map<String, List<String>> _sources(Map<String, dynamic> state) {
    final sources = state['sources'];
    if (sources is! Map) {
      throw const LxSourceException('script', VideoStrings.lxInvalidScript);
    }
    return {
      for (final key in ['tx', 'wy', 'kg'])
        if (sources[key] is Map &&
            sources[key]['type'] == 'music' &&
            sources[key]['actions'] is List &&
            (sources[key]['actions'] as List).contains('musicUrl') &&
            sources[key]['qualitys'] is List)
          key: (sources[key]['qualitys'] as List)
              .whereType<String>()
              .where(['128k', '320k', 'flac', 'flac24bit'].contains)
              .toSet()
              .toList(),
    };
  }

  @override
  Future<String> resolve(
    LxSourceConfig config,
    CustomSourceRequest request, {
    CancelToken? cancelToken,
  }) async {
    final platform = lxPlatformV3(request.platform);
    final quality = lxQuality(request.quality);
    final callback = request.purpose == CustomSourcePurpose.play
        ? _playbackTiming
        : null;
    final clock = callback == null ? null : (Stopwatch()..start());
    final timingId = callback == null ? null : 'lx-play-${++_timingSerial}';
    void timing(String stage, [String? errorCode]) {
      if (callback == null) return;
      try {
        callback(stage, {
          'requestId': timingId,
          'platform': platform,
          'quality': quality,
          'elapsedMs': clock!.elapsedMilliseconds,
          'errorCode': ?errorCode,
        });
      } catch (_) {
        // 诊断记录失败不影响取源。
      }
    }

    if (!(config.sources[platform]?.contains(quality) ?? false)) {
      timing('error', 'quality');
      throw const LxSourceException(
        'quality',
        VideoStrings.customSourceQualityUnsupported,
      );
    }
    final token = cancelToken ?? CancelToken();
    final music = <String, dynamic>{
      if (request.platform != PlatformType.kugou) 'songmid': request.song.id,
      'name': request.song.name,
      'singer': request.song.artistNames,
      'albumName': request.song.album?.name ?? '',
      'source': platform,
      'interval': request.song.duration.inSeconds,
      if (request.platform == PlatformType.kugou) ...{
        'hash': request.song.id,
        'albumId': request.song.albumId ?? request.song.album?.id ?? '',
      },
    };
    timing('metadata.begin');
    if (request.platform == PlatformType.qq) {
      try {
        music.addAll(
          qqInfoCancellable != null
              ? await qqInfoCancellable!(request.song.id, token)
              : await qqInfo?.call(request.song.id) ?? {},
        );
      } catch (_) {
        timing('metadata.error', 'unavailable');
        // 缺详情时仍允许只需songmid的源；不伪造数字songId。
      }
    } else if (request.platform == PlatformType.kugou && kugouInfo != null) {
      try {
        music.addAll(await kugouInfo!(request.song.id, token));
      } catch (_) {
        timing('metadata.error', 'unavailable');
        // 详情临时不可用时保留真实hash，不补造audio_id或高音质hash。
      }
    }
    timing('metadata.end');
    if (token.isCancelled) {
      timing('error', 'cancelled');
      throw _cancelled;
    }
    final state = await _run(
      config.script,
      classifyPlaybackHttp:
          _classifyPlaybackHttp && request.purpose == CustomSourcePurpose.play,
      request: {
        'action': 'musicUrl',
        'source': platform,
        'info': {'type': quality, 'musicInfo': music},
      },
      cancelToken: token,
      timing: callback == null ? null : timing,
    );
    final value = state['result'];
    if (value is! String || value.length > 8192) {
      timing('error', 'url');
      throw const LxSourceException('url', SourceStrings.invalidUrl);
    }
    return value;
  }

  static const _cancelled = LxSourceException(
    'cancelled',
    SourceStrings.requestCancelled,
  );

  Future<Map<String, dynamic>> _run(
    String script, {
    Map<String, dynamic>? request,
    CancelToken? cancelToken,
    bool classifyPlaybackHttp = false,
    void Function(String stage, [String? errorCode])? timing,
  }) async {
    final id = 'lx3-${DateTime.now().microsecondsSinceEpoch}-${++_serial}';
    var finished = false;
    var resolving = false;
    var requestCount = 0;
    LxSourceException? networkFailure;
    final requests = <int, CancelToken>{};
    final info = <String, dynamic>{
      'name': 'custom',
      'version': '',
      'description': '',
      'author': '',
      'homepage': '',
      'rawScript': '',
    };
    for (final match in RegExp(
      r'^\s*(?:\*|//)?\s*@([a-zA-Z]+)\s+([^\r\n]+)',
      multiLine: true,
    ).allMatches(script)) {
      if (info.containsKey(match[1]) && match[1] != 'rawScript') {
        info[match[1]!] = match[2]!
            .replaceFirst(RegExp(r'\s*\*/\s*$'), '')
            .trim();
      }
    }
    Future<Map<String, dynamic>> execute() async {
      timing?.call('sandbox.create.begin');
      await sandbox.create(id);
      timing?.call('sandbox.create.end');
      if (finished) return {};
      timing?.call('vendor.begin');
      await sandbox.evaluate(
        id,
        '${lxV2Prelude(await _vendors(), List.generate(65536, (_) => _random.nextInt(256)))}\n;"prepared";',
      );
      timing?.call('vendor.end');
      timing?.call('scriptInit.begin');
      await sandbox.evaluate(
        id,
        'globalThis.__lxScriptInfo=${jsonEncode(info)};"info";',
      );
      for (var offset = 0; offset < script.length; offset += 100000) {
        if (finished) return {};
        await sandbox.evaluate(
          id,
          '__lxScriptInfo.rawScript+=${jsonEncode(script.substring(offset, min(offset + 100000, script.length)))};"chunk";',
        );
      }
      await sandbox.evaluate(
        id,
        '${lxV3Bootstrap(environment: environment)}\n;try {\n$script\n} catch (e) { __lxHost.loadError(e); }\n;"loaded";',
      );
      timing?.call('scriptInit.loaded');
      while (!finished) {
        final state = jsonDecode(
          await sandbox.evaluate(id, '__lxHost.drain()'),
        ) as Map<String, dynamic>;
        if (state['error'] != null) {
          final message = '${state['error']}';
          final missing = RegExp(
            r'^(?:unsupported: |(?:ReferenceError: )?)([a-zA-Z_][a-zA-Z0-9_.]*)(?: is not defined)?$',
          ).firstMatch(message);
          if (missing != null &&
              (message.startsWith('unsupported: ') ||
                  message.endsWith(' is not defined'))) {
            throw LxSourceException(
              'script',
              VideoStrings.lxUnsupportedApi(missing[1]!),
            );
          }
          if (classifyPlaybackHttp &&
              networkFailure?.code == 'httpsRequired' &&
              !resolving &&
              state['ready'] != true) {
            // 初始化明确失败且尚未声明任何能力，下一音质也会走同一启动路径。
            throw const LxSourceException(
              'httpsRequiredAtInit',
              ExpandedStrings.sourceHttpUnsupported,
            );
          }
          throw networkFailure ??
              LxSourceException(
                resolving ? 'resolve' : 'script',
                resolving
                    ? SourceStrings.resolveFailed
                    : VideoStrings.lxScriptFailed,
              );
        }
        if (state['ready'] == true) {
          if (request == null || (resolving && state['done'] == true)) {
            if (resolving) timing?.call('musicUrl.result');
            return state;
          }
          if (!resolving) {
            timing?.call('scriptInit.end');
            if (classifyPlaybackHttp &&
                networkFailure?.code == 'httpsRequired') {
              // 脚本可自行回退，启动成功后不可把早先的 HTTP 错报给当前档位。
              networkFailure = null;
            }
            final qualities = _sources(state)[request['source']];
            if (!(qualities?.contains((request['info'] as Map)['type']) ??
                false)) {
              throw const LxSourceException(
                'quality',
                VideoStrings.customSourceQualityUnsupported,
              );
            }
            timing?.call('musicUrl.begin');
            await sandbox.evaluate(
              id,
              '__lxHost.resolve(${jsonEncode(request)});"requested";',
            );
            resolving = true;
          }
        }
        final queue = state['queue'];
        if (queue is List) {
          for (final raw in queue) {
            if (raw is! Map || raw['id'] is! int) continue;
            final jobId = raw['id'] as int;
            if (raw['cancel'] == true) {
              requests.remove(jobId)?.cancel();
              continue;
            }
            if (++requestCount > 32 || requests.length >= 4) {
              throw const LxSourceException(
                'script',
                VideoStrings.lxRequestLimit,
              );
            }
            final token = CancelToken();
            requests[jobId] = token;
            unawaited(() async {
              final response = await _http(
                Map<String, dynamic>.from(raw),
                token,
                requestId: id,
                phase: resolving ? 'musicUrl' : 'initialize',
              );
              if (finished || requests[jobId] != token || token.isCancelled) {
                return;
              }
              final status = response['statusCode'];
              if (status == 429) {
                networkFailure = const LxSourceException(
                  'rateLimited',
                  ExpandedStrings.sourceRateLimited,
                );
              } else if (response['error'] == 'https_required') {
                networkFailure = LxSourceException(
                  classifyPlaybackHttp ? 'httpsRequired' : 'network',
                  ExpandedStrings.sourceHttpUnsupported,
                );
              } else if (response['error'] != null) {
                networkFailure = const LxSourceException(
                  'network',
                  ExpandedStrings.sourceNetworkFailed,
                );
              }
              requests.remove(jobId);
              try {
                await sandbox.evaluate(
                  id,
                  '__lxHost.response($jobId,${jsonEncode(response)});"received";',
                );
              } catch (_) {
                if (!finished) {
                  networkFailure = const LxSourceException(
                    'script',
                    VideoStrings.lxScriptFailed,
                  );
                }
              }
            }());
          }
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      return {};
    }

    try {
      if (cancelToken?.isCancelled == true) throw _cancelled;
      return await Future.any<Map<String, dynamic>>([
        execute(),
        if (cancelToken != null)
          cancelToken.whenCancel.then((_) => throw _cancelled),
      ]).timeout(timeout);
    } on LxSourceException catch (error) {
      timing?.call('error', error.code);
      rethrow;
    } on TimeoutException {
      timing?.call('error', networkFailure?.code ?? 'timeout');
      throw networkFailure ??
          const LxSourceException('timeout', VideoStrings.lxTimedOut);
    } on MissingPluginException {
      timing?.call('error', 'unsupported');
      throw const LxSourceException(
        'unsupported',
        VideoStrings.lxDeviceUnsupported,
      );
    } on PlatformException catch (error) {
      timing?.call(
        'error',
        error.code == 'unsupported' ? 'unsupported' : 'script',
      );
      throw LxSourceException(
        error.code == 'unsupported' ? 'unsupported' : 'script',
        error.code == 'unsupported'
            ? VideoStrings.lxDeviceUnsupported
            : VideoStrings.lxScriptFailed,
      );
    } catch (_) {
      timing?.call('error', 'script');
      throw const LxSourceException('script', VideoStrings.lxScriptFailed);
    } finally {
      finished = true;
      for (final token in requests.values) {
        token.cancel();
      }
      timing?.call('close.begin');
      try {
        await sandbox.close(id);
      } catch (_) {}
      timing?.call('close.end');
    }
  }

  Future<Map<String, dynamic>> _http(
    Map<String, dynamic> job,
    CancelToken token, {
    required String requestId,
    required String phase,
  }) async {
    String? host;
    void diagnostic(String event, [Map<String, Object?> fields = const {}]) =>
        emitLxDiagnostic(_networkDiagnostics, event, {
          'requestId': requestId,
          'phase': phase,
          'host': ?host,
          ...fields,
        });
    Map<String, dynamic> rejected(String reason) {
      diagnostic('runtime.http.rejected', {'reason': reason});
      return {'error': reason};
    }

    try {
      final rawUri = Uri.tryParse('${job['url']}');
      if (rawUri != null && rawUri.host.length <= 253) host = rawUri.host;
      if (rawUri?.scheme == 'http') return rejected('https_required');
      final uri = lxImportUri('${job['url']}');
      host = uri.host.length <= 253 ? uri.host : null;
      final options = job['options'] is Map
          ? Map<String, dynamic>.from(job['options'] as Map)
          : <String, dynamic>{};
      final method = '${options['method'] ?? 'GET'}'.toUpperCase();
      if (!['GET', 'POST', 'HEAD'].contains(method) ||
          options.containsKey('formData')) {
        return rejected('unsupported_request');
      }
      final headers = options['headers'] is Map
          ? Map<String, dynamic>.from(options['headers'] as Map)
          : <String, dynamic>{};
      headers.removeWhere(
        (key, _) => [
          'host',
          'cookie',
          'connection',
          'content-length',
        ].contains(key.toLowerCase()),
      );
      final form = options['form'];
      final data = form is Map
          ? form.entries
                .map(
                  (e) =>
                      '${Uri.encodeQueryComponent('${e.key}')}=${Uri.encodeQueryComponent('${e.value}')}',
                )
                .join('&')
          : options['body'];
      if (utf8.encode(jsonEncode(data)).length > 65536) {
        return rejected('request_size');
      }
      final milliseconds = options['timeout'] is num
          ? (options['timeout'] as num).toInt().clamp(1, 10000)
          : 10000;
      diagnostic('runtime.http.begin', {'method': method});
      final response = await dio.requestUri<ResponseBody>(
        uri,
        data: data,
        cancelToken: token,
        options: Options(
          method: method,
          headers: headers,
          contentType: form is Map ? Headers.formUrlEncodedContentType : null,
          responseType: ResponseType.stream,
          followRedirects: false,
          maxRedirects: 0,
          validateStatus: (_) => true,
          sendTimeout: Duration(milliseconds: milliseconds),
          receiveTimeout: Duration(milliseconds: milliseconds),
        ),
      );
      final bytes = <int>[];
      await for (final chunk in response.data!.stream) {
        if (token.isCancelled) return rejected('cancelled');
        if (bytes.length + chunk.length > 512 * 1024) {
          return rejected('response_size');
        }
        bytes.addAll(chunk);
      }
      final raw = utf8.decode(bytes, allowMalformed: true);
      Object? body = raw;
      try {
        body = jsonDecode(raw);
      } catch (_) {}
      diagnostic('runtime.http.completed', {
        'httpStatus': response.statusCode,
        'bytes': bytes.length,
      });
      return {
        'statusCode': response.statusCode,
        'statusMessage': response.statusMessage ?? '',
        'headers': response.headers.map.map(
          (key, value) => MapEntry(key, value.join(', ')),
        ),
        'rawBase64': base64Encode(bytes),
        'body': body,
        'bytes': bytes.length,
      };
    } catch (error) {
      diagnostic('runtime.http.failed', lxDiagnosticFailure(error));
      return {'error': 'request_failed'};
    }
  }
}
