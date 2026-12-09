import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:audio_session/audio_session.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart' as just_audio;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:mconnect/core/network/platform_http.dart';
import 'package:mconnect/features/player/data/ik_playback_clock_backend.dart';
import 'package:mconnect/features/player/data/media_kit_windows_audio_controller.dart';
import 'package:mconnect/features/player/data/playback_notification_service.dart';
import 'package:mconnect/features/player/data/player_audio_controller.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/platform/kugou/kugou_api.dart';
import 'package:mconnect/video_app/built_in/bundled_source_assets.dart';
import 'package:mconnect/video_app/built_in/catalog.dart';
import 'package:mconnect/video_app/built_in/catalog_sandbox.dart';
import 'package:mconnect/video_app/data/ik_qq_authenticated_playback_api.dart';
import 'package:mconnect/video_app/data/ik_qq_guest_standard_recovery.dart';
import 'package:mconnect/video_app/data/video_kugou_catalog.dart';
import 'package:mconnect/video_app/ios/ios_lx_sandbox.dart';
import 'package:mconnect/video_app/ik/ik_version.dart';
import 'package:mconnect/video_app/lx_source/lx_diagnostics.dart';
import 'package:mconnect/video_app/lx_source/lx_http.dart';
import 'package:mconnect/video_app/lx_source/lx_runtime.dart';
import 'package:mconnect/video_app/lx_source/lx_runtime_v3.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';
import 'package:mconnect/video_app/windows/ik_serialized_windows_lx_sandbox.dart';
import 'package:mconnect/video_app/windows/managed_windows_lx_sandbox.dart';

import 'source_playback_gate.dart';

// 三端独立正式验收入口。私人输入在构建后本机注入；不读写用户音源、账号或设置。
final _status = ValueNotifier<String>('正在读取本机注入的候选与真实歌曲样本');
final _entries = <Map<String, Object?>>[];
final _asyncErrors = <Map<String, Object?>>[];
final _runStarted = DateTime.now().toUtc().toIso8601String();
var _finished = false;

void main() {
  runZonedGuarded(
    () {
      final binding = WidgetsFlutterBinding.ensureInitialized();
      runApp(
        MaterialApp(
          title: 'LukMusic 音源播放验收',
          home: Scaffold(
            appBar: AppBar(title: const Text('LukMusic 音源播放验收')),
            body: SafeArea(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: ValueListenableBuilder<String>(
                  valueListenable: _status,
                  builder: (_, text, _) => Text(text),
                ),
              ),
            ),
          ),
        ),
      );
      binding.addPostFrameCallback((_) => unawaited(_run()));
    },
    (error, _) {
      final safe = lxDiagnosticFailure(error);
      _asyncErrors.add(safe);
      _record('ASYNC_ERROR', safe);
      if (!_finished) _status.value = '验收发生异步错误，等待当前项收尾；本次不能作为通过证据。';
    },
  );
}

void _record(String kind, Map<String, Object?> value) {
  // 仅输出受控标识、摘要、阶段与数值，不输出脚本、歌曲名、URL 或异常原文。
  // ignore: avoid_print
  print('LUKMUSIC_SOURCE_PLAYBACK_$kind=${jsonEncode(value)}');
}

Future<void> _run() async {
  SourcePlaybackPlan? plan;
  IkBundledSourceManifest? manifest;
  File? report;
  Dio? qqDio, kugouDio, sourceDio;
  ManagedWindowsLxSandbox? windows;
  Object? failure;
  try {
    if (!Platform.isWindows && !Platform.isAndroid && !Platform.isIOS) {
      throw const LxSourceException('unsupported', '需要 Windows、Android 或 iOS');
    }
    final assets = IkBundledSourceAssets();
    manifest = await assets.loadManifest();
    if (manifest.productVersion != IkVersion.version ||
        manifest.productBuild != IkVersion.build) {
      throw const LxSourceException('buildMismatch', '候选清单与编译版本不一致');
    }
    plan = SourcePlaybackPlan.fromJson(
      jsonDecode(
        await rootBundle.loadString('assets/source-acceptance/samples.json'),
      ) as Map<String, dynamic>,
    );
    final directory = Platform.isAndroid
        ? await getExternalStorageDirectory()
        : await getApplicationDocumentsDirectory();
    if (directory == null) throw const FileSystemException('验收报告目录不可用');
    final reportDirectory = Directory(
      p.join(directory.path, 'lukmusic-source-acceptance'),
    );
    await reportDirectory.create(recursive: true);
    report = File(
      p.join(
        reportDirectory.path,
        '${plan.runId}-${Platform.operatingSystem}.json',
      ),
    );
    final catalog = await IkSourceCatalog.load();
    final runtime = '${Platform.operatingSystem}-lx3';
    final candidates = <SourcePlaybackCandidate>[];
    for (final source in manifest.sources) {
      final publicMatches = catalog.entries
          .where((e) => e.contentSha256 == source.sha256)
          .toList();
      final blocked = publicMatches.any((e) => e.blockReason(runtime) != null);
      candidates.add(
        SourcePlaybackCandidate(
          sourceKey: source.sourceKey,
          name: source.name,
          version: source.version,
          rawSha256: source.sha256,
          // 按原始正文识别限制，不允许仅删除 publicSourceKey 就绕过目录策略。
          policyBlock: blocked ? 'catalogPolicyBlocked' : null,
          readScript: () => assets.readScript(source),
        ),
      );
    }
    qqDio = createPlatformDio(
      platform: PlatformType.qq,
      headers: {
        'User-Agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
        'Referer': 'https://y.qq.com/',
        'Origin': 'https://y.qq.com',
      },
    );
    kugouDio = createPlatformDio(
      platform: PlatformType.kugou,
      headers: {
        'User-Agent': 'Mozilla/5.0 (Linux; Android 11) AppleWebKit/537.36',
      },
    );
    final qqApi = IkQqAuthenticatedPlaybackApi(
      dio: qqDio,
      session: () => const IkQqGuestSession(
        authenticated: false,
        complete: false,
        busy: false,
        epoch: 0,
        revision: 0,
      ),
    );
    final kugouCatalog = VideoKugouCatalog(api: KugouApi(dio: kugouDio));
    sourceDio = createLxDio();
    const hostPath = String.fromEnvironment('LUKMUSIC_SOURCE_HOST_PATH');
    windows = Platform.isWindows
        ? ManagedWindowsLxSandbox(hostPath: hostPath.isEmpty ? null : hostPath)
        : null;
    final LxSandbox sandbox = windows == null
        ? Platform.isIOS
              ? const IosLxSandbox()
              : const MethodChannelLxSandbox()
        : IkCatalogSandbox(IkSerializedWindowsLxSandbox(windows));
    final diagnostics = SourcePlaybackDiagnostics();
    final engine =
        LxSourceRuntimeV3(
            sandbox: sandbox,
            dio: sourceDio,
            environment: Platform.isWindows ? 'desktop' : 'mobile',
            qqInfoCancellable: (id, token) => diagnostics.metadata(
              'tx',
              () => qqApi.withCancellation(
                token,
                () async => (await qqApi.ensureMetadata(id))?.lxInfo ?? {},
              ),
            ),
            kugouInfo: (id, token) => diagnostics.metadata(
              'kg',
              () => kugouCatalog.musicInfo(id, token),
            ),
          )
          ..enablePlaybackHttpClassification()
          ..enableNetworkDiagnostics(diagnostics.record);
    if (Platform.isAndroid) {
      await AudioServicePlayerController.instance.setAllowConcurrentPlayback(
        false,
      );
      await AudioServicePlayerController.instance.initializeVideoMusic();
    } else if (Platform.isIOS) {
      await (await AudioSession.instance).configure(
        const AudioSessionConfiguration.music(),
      );
    }
    _record('START', {
      'schemaVersion': 1,
      'runId': plan.runId,
      'runtime': runtime,
      'startedAtUtc': _runStarted,
      'productVersion': manifest.productVersion,
      'productBuild': manifest.productBuild,
      'candidateCount': candidates.length,
      'sampleCount': plan.samples.length,
      'authentication': 'guest_no_saved_credentials',
      'qualityPolicy': 'first_declared_128k_320k_flac_flac24bit',
      'networkPolicy': 'existing_https_public_dns',
      'humanListening': 'unknown',
    });
    await SourcePlaybackGate(
      engine: engine,
      diagnostics: diagnostics,
      playAudio: (uri, sample) => _playAudio(uri, sample, diagnostics),
    ).run(
      candidates: candidates,
      plan: plan,
      onStage: (source, phase) => _status.value =
          '${_entries.length + 1}/${candidates.length}\n$source\n$phase\n\n'
          '将实际播放短片段，并自动暂停、继续。听感须另行确认。',
      onEntry: (entry) {
        _entries.add(entry);
        _record('ENTRY', entry);
      },
    );
  } catch (error) {
    failure = error;
  } finally {
    qqDio?.close(force: true);
    kugouDio?.close(force: true);
    sourceDio?.close(force: true);
    try {
      await windows?.shutdown();
      if (Platform.isAndroid) {
        await AudioServicePlayerController.instance.dispose();
      }
    } catch (error) {
      failure ??= error;
    }
  }
  final complete =
      failure == null &&
      _asyncErrors.isEmpty &&
      manifest != null &&
      _entries.length == manifest.sources.length &&
      _entries.isNotEmpty;
  final passed = _entries.where((e) => e['transportPassed'] == true).length;
  final summary = <String, Object?>{
    'schemaVersion': 1,
    'runId': plan?.runId,
    'runtime': '${Platform.operatingSystem}-lx3',
    'startedAtUtc': _runStarted,
    'finishedAtUtc': DateTime.now().toUtc().toIso8601String(),
    'productVersion': manifest?.productVersion,
    'productBuild': manifest?.productBuild,
    'complete': complete,
    'expectedCandidates': manifest?.sources.length,
    'reportedCandidates': _entries.length,
    'transportPassed': passed,
    'transportFailedOrBlocked': _entries.length - passed,
    'nativePcmEvidence': 'unknown',
    'humanListening': 'unknown',
    'asyncErrors': _asyncErrors,
    if (failure != null) ...lxDiagnosticFailure(failure),
  };
  try {
    if (report != null) {
      await report.writeAsString(
        const JsonEncoder.withIndent('  ')
            .convert({'summary': summary, 'entries': _entries}),
        flush: true,
      );
      _record('REPORT', {'path': report.path});
    }
  } catch (error) {
    summary['reportWriteFailure'] = lxDiagnosticFailure(error);
  }
  _finished = true;
  _record('SUMMARY', summary);
  _status.value =
      '${complete ? '全部候选已报告' : '报告未完成'}\n'
      '单源传输与播放控制通过 $passed/${_entries.length}。\n'
      '原生 PCM 帧与人工听感未自动确认，不据此宣称实际有声。\n\n'
      '${_entries.map((e) => '${e['sourceKey']}：${e['transportPassed'] == true ? '传输与控制通过' : '失败或受限'}').join('\n')}';
  // COMPLETE 是覆盖完整性，不是所有候选可用或听感通过。
  // ignore: avoid_print
  print(
    'LUKMUSIC_SOURCE_PLAYBACK_GATE=${complete ? 'COMPLETE' : 'INCOMPLETE'}',
  );
}

Future<SourcePlaybackEvidence> _playAudio(
  Uri uri,
  SourcePlaybackSample sample,
  SourcePlaybackDiagnostics diagnostics,
) async {
  final evidence = <String, Object?>{};
  var stage = 'mediaProbe';
  PlayerAudioController? audio;
  final subscriptions = <StreamSubscription<dynamic>>[];
  Object? backendError;
  Duration duration = Duration.zero;
  just_audio.ProcessingState? processingState;
  try {
    final probe = await _probeAudio(uri, diagnostics);
    evidence.addAll({
      'mediaProbe': 'passed',
      'container': probe.container,
      'headerBytes': probe.bytes,
      'mediaHeader': probe.header,
    });
    final PlayerAudioController active = Platform.isWindows
        ? MediaKitWindowsAudioController()
        : Platform.isAndroid
        ? AudioServicePlayerController.instance
        : JustAudioController();
    audio = active;
    void onError(Object error, StackTrace _) => backendError ??= error;
    subscriptions.add(
      active.durationStream.listen((value) {
        if (value != null) duration = value;
      }, onError: onError),
    );
    subscriptions.add(
      active.playerStateStream.listen((value) {
        processingState = value.processingState;
      }, onError: onError),
    );
    subscriptions.add(active.positionStream.listen((_) {}, onError: onError));
    stage = 'audioLoad';
    await active.setUrl(uri.toString()).timeout(const Duration(seconds: 25));
    await active.setVolume(0.5);
    await _until(
      () =>
          processingState == just_audio.ProcessingState.ready &&
          duration > Duration.zero,
      backendError: () => backendError,
      seconds: 12,
    );
    evidence.addAll({
      'audioLoad': 'passed',
      'loadedDurationMs': duration.inMilliseconds,
    });
    final tolerance = max(3000, sample.song.duration.inMilliseconds ~/ 20);
    if ((duration.inMilliseconds - sample.song.duration.inMilliseconds).abs() >
        tolerance) {
      throw const LxSourceException('durationMismatch', '音频时长与真实样本不一致');
    }
    stage = 'mediaIdentity';
    IkPlaybackClockIdentity? identity;
    Future<bool> matches() async {
      if (active is JustAudioController) {
        final source = active.player.audioSource;
        return source is just_audio.UriAudioSource && source.uri == uri;
      }
      if (active is IkPlaybackClockBackend) {
        final clock = active as IkPlaybackClockBackend;
        final current = await clock.readPlaybackClockIdentity(uri.toString());
        if (current == null || (identity != null && identity != current)) {
          return false;
        }
        identity = current;
        return true;
      }
      return false;
    }

    if (!await matches()) {
      throw const LxSourceException('mediaIdentity', '当前播放器媒体身份不匹配');
    }
    stage = 'play';
    final before = active.position;
    unawaited(
      active.play().catchError((Object error, StackTrace _) {
        backendError ??= error;
      }),
    );
    await _until(
      () =>
          active.playing &&
          active.position - before >= const Duration(milliseconds: 1500),
      backendError: () => backendError,
      seconds: 15,
    );
    final advanced = (active.position - before).inMilliseconds;
    evidence['positionAdvanceMs'] = advanced;
    stage = 'pause';
    await active.pause().timeout(const Duration(seconds: 5));
    final paused = active.position;
    await Future<void>.delayed(const Duration(milliseconds: 800));
    final pauseDrift = (active.position - paused).inMilliseconds.abs();
    if (active.playing || pauseDrift > 250) {
      throw const LxSourceException('pauseDrift', '暂停后仍推进');
    }
    evidence['pauseDriftMs'] = pauseDrift;
    stage = 'resume';
    final resumeStart = active.position;
    unawaited(
      active.play().catchError((Object error, StackTrace _) {
        backendError ??= error;
      }),
    );
    await _until(
      () =>
          active.playing &&
          active.position - resumeStart >= const Duration(milliseconds: 1500),
      backendError: () => backendError,
      seconds: 15,
    );
    final resumed = (active.position - resumeStart).inMilliseconds;
    if (!await matches()) {
      throw const LxSourceException('mediaIdentity', '恢复后媒体身份不匹配');
    }
    return SourcePlaybackEvidence(
      container: probe.container,
      headerBytes: probe.bytes,
      loadedDurationMs: duration.inMilliseconds,
      positionAdvanceMs: advanced,
      pauseDriftMs: pauseDrift,
      resumeAdvanceMs: resumed,
      mediaIdentityMatched: true,
      mediaHeader: probe.header,
    );
  } catch (error) {
    if (error is SourcePlaybackAudioFailure) rethrow;
    if (stage == 'mediaProbe') {
      diagnostics.record('media.probe.failed', lxDiagnosticFailure(error));
    }
    throw SourcePlaybackAudioFailure(
      stage,
      sourcePlaybackAudioErrorCode(stage, error),
      evidence: {...evidence, ...lxDiagnosticFailure(error)},
    );
  } finally {
    for (final subscription in subscriptions) {
      await subscription.cancel();
    }
    try {
      await audio?.stop().timeout(const Duration(seconds: 5));
      if (audio != null && !Platform.isAndroid) {
        await audio.dispose().timeout(const Duration(seconds: 5));
      }
    } catch (_) {
      // 无法回收不能发布通过证据，不泄露后端原始异常。
      throw SourcePlaybackAudioFailure(
        'cleanup',
        'audioCleanup',
        evidence: evidence,
      );
    }
  }
}

Future<void> _until(
  bool Function() ready, {
  required Object? Function() backendError,
  required int seconds,
}) async {
  final deadline = DateTime.now().add(Duration(seconds: seconds));
  while (!ready()) {
    if (backendError() != null) {
      throw const LxSourceException('audioBackend', '原生播放器报告失败');
    }
    if (DateTime.now().isAfter(deadline)) throw TimeoutException('验收阶段超时');
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  if (backendError() != null) {
    throw const LxSourceException('audioBackend', '原生播放器报告失败');
  }
}

Future<({String container, int bytes, Map<String, Object?> header})>
_probeAudio(Uri original, SourcePlaybackDiagnostics diagnostics) async {
  final dio = createLxDio();
  final token = CancelToken();
  final timeout = Timer(const Duration(seconds: 20), () => token.cancel());
  try {
    var uri = original;
    for (var redirects = 0; redirects <= 5; redirects++) {
      diagnostics.record('media.probe.begin', {'host': uri.host});
      final response = await dio.getUri<ResponseBody>(
        uri,
        cancelToken: token,
        options: Options(
          responseType: ResponseType.stream,
          followRedirects: false,
          validateStatus: (_) => true,
          receiveTimeout: const Duration(seconds: 12),
          headers: {'Range': 'bytes=0-8191'},
        ),
      );
      diagnostics.record('media.probe.response', {
        'host': uri.host,
        'httpStatus': response.statusCode,
      });
      if ([301, 302, 303, 307, 308].contains(response.statusCode)) {
        await response.data?.stream.listen((_) {}).cancel();
        final location = response.headers.value('location');
        if (location == null || redirects == 5) {
          throw const LxSourceException('mediaRedirect', '媒体重定向失败');
        }
        uri = lxImportUri(uri.resolve(location).toString());
        continue;
      }
      if (response.statusCode != 200 && response.statusCode != 206) {
        await response.data?.stream.listen((_) {}).cancel();
        throw const LxSourceException('mediaHttp', '媒体请求失败');
      }
      final bytes = <int>[];
      await for (final chunk in response.data!.stream) {
        bytes.addAll(chunk.take(8192 - bytes.length));
        if (bytes.length >= 8192) break;
      }
      final container = sourcePlaybackAudioContainer(bytes);
      final header = sourcePlaybackMediaHeader(bytes);
      if (container == 'unknown') {
        throw SourcePlaybackAudioFailure(
          'mediaProbe',
          'mediaNotAudio',
          evidence: {'mediaProbe': 'failed', 'mediaHeader': header},
        );
      }
      return (container: container, bytes: bytes.length, header: header);
    }
    throw const LxSourceException('mediaRedirect', '媒体重定向失败');
  } finally {
    timeout.cancel();
    token.cancel();
    dio.close(force: true);
  }
}
