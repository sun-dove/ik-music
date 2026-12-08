import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/custom_source/custom_source_models.dart';
import 'package:mconnect/video_app/ios/ios_lx_sandbox.dart';
import 'package:mconnect/video_app/lx_source/lx_runtime_v3.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';

// 正式验收入口：真实 iOS WK 沙箱与共享运行时；所有 HTTP 由内存适配器回答。
final _status = ValueNotifier<String>('正在启动 iOS 音源验收');
var _currentStep = 'startup';
var _reported = false;

void main() {
  runZonedGuarded(() {
    final binding = WidgetsFlutterBinding.ensureInitialized();
    runApp(
      MaterialApp(
        title: 'LukMusic iOS 音源验收',
        home: Scaffold(
          appBar: AppBar(title: const Text('LukMusic iOS 音源验收')),
          body: SafeArea(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: ValueListenableBuilder<String>(
                  valueListenable: _status,
                  builder: (context, value, child) => Text(value),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    binding.addPostFrameCallback((_) => unawaited(_run()));
  }, (error, stack) => _finish(error: error));
}

void _finish({Object? error}) {
  if (_reported) return;
  _reported = true;
  final reason = error is _GateFailure
      ? error.reason
      : error is LxSourceException
      ? error.code
      : 'unexpected';
  _status.value = error == null
      ? '音源运行时验收通过。后台播放仍需独立真机验收。'
      : '验收未通过：$_currentStep / $reason';
  // CI 只按此唯一终态标记判定，不因界面已启动而视为通过。
  // ignore: avoid_print
  print(
    error == null
        ? 'LUKMUSIC_IOS_RUNTIME_GATE=PASS'
        : 'LUKMUSIC_IOS_RUNTIME_GATE=FAIL:$_currentStep/$reason',
  );
}

Future<void> _step(
  String id,
  String label,
  Future<void> Function() action,
) async {
  if (_reported) throw const _GateFailure('stopped_after_failure');
  _currentStep = id;
  _status.value = label;
  await action();
}

Future<void> _run() async {
  final adapter = _FixtureAdapter();
  final dio = Dio()..httpClientAdapter = adapter;
  const sandbox = IosLxSandbox();
  final engine = LxSourceRuntimeV3(sandbox: sandbox, dio: dio);
  try {
    _require(Platform.isIOS, 'ios_required');
    late Map<String, List<String>> sources;
    await _step('inspect', '正在检查真实脚本初始化与能力声明', () async {
      sources = await engine.inspect(_fixtureScript);
      _require(
        jsonEncode(sources) ==
            jsonEncode({
              'tx': ['128k', '320k'],
              'wy': ['128k', '320k'],
              'kg': ['128k', '320k'],
            }),
        'sources_mismatch',
      );
    });
    final initializationEvents = <(String, Map<String, Object?>)>[];
    final initializationEngine = LxSourceRuntimeV3(sandbox: sandbox, dio: dio)
      ..enableNetworkDiagnostics(
        (event, fields) => initializationEvents.add((event, fields)),
      );
    await _step('initialize_http', '正在检查初始化 HTTP 响应后的真实就绪', () async {
      final initialized = await initializationEngine.inspect(
        _initializationHttpScript,
      );
      _require(
        jsonEncode(initialized) ==
            jsonEncode({
              'tx': ['128k'],
            }),
        'initialize_sources_mismatch',
      );
      _require(adapter.initializations == 1, 'initialize_request_missing');
      _require(
        initializationEvents.any(
          (entry) =>
              entry.$1 == 'runtime.http.completed' &&
              entry.$2['phase'] == 'initialize' &&
              entry.$2['httpStatus'] == 200,
        ),
        'initialize_response_missing',
      );
    });
    await _step('initialize_http_rejected', '正在检查初始化请求被拒绝后的错误分类', () async {
      initializationEvents.clear();
      await _expectError(
        'network',
        () => initializationEngine.inspect(
          _initializationHttpScript.replaceFirst(
            'https://fixture.invalid/initialize',
            'http://fixture.invalid/initialize',
          ),
        ),
      );
      _require(adapter.initializations == 1, 'rejected_request_was_sent');
      _require(
        initializationEvents.length == 1 &&
            initializationEvents.single.$1 == 'runtime.http.rejected' &&
            initializationEvents.single.$2['phase'] == 'initialize' &&
            initializationEvents.single.$2['reason'] == 'https_required',
        'initialize_rejection_mismatch',
      );
    });
    await _step('resolve', '正在检查加密、压缩与异步响应后的取流', () async {
      final config = _config(_fixtureScript, sources);
      for (final platform in [
        PlatformType.qq,
        PlatformType.netease,
        PlatformType.kugou,
      ]) {
        final key = lxPlatformV3(platform);
        final value = await engine.resolve(config, _request(platform));
        _require(
          value == 'https://fixture.invalid/audio/$key/fixture-$key/128k.mp3',
          'resolved_url_mismatch',
        );
      }
      _require(
        adapter.finished.join(',') == 'second,first,second,first,second,first',
        'response_order_mismatch',
      );
    });
    await _step('script_errors', '正在检查语法错误与异步拒绝的分类', () async {
      await _expectError('script', () => engine.inspect('const broken = ;'));
      final rejected = _waitingScript.replaceFirst(
        'new Promise(() => {})',
        "Promise.reject(Error('fixture-rejected'))",
      );
      await _expectError(
        'resolve',
        () => engine.resolve(
          _config(rejected, {
            'tx': ['128k'],
          }),
          _request(PlatformType.qq),
        ),
      );
    });
    await _step('native_timeout', '正在检查无限循环的原生超时与清理', () async {
      // 外层给 30 秒，保证先验证原生 12 秒超时经过 Dart 包装的分类。
      final slow = LxSourceRuntimeV3(
        sandbox: sandbox,
        dio: dio,
        timeout: const Duration(seconds: 30),
      );
      final clock = Stopwatch()..start();
      await _expectError('timeout', () => slow.inspect('while (true) {}'));
      _require(
        clock.elapsed < const Duration(seconds: 22),
        'native_timeout_late',
      );
    });
    await _step('cancel', '正在检查解析中取消与关闭后恢复', () async {
      final token = CancelToken();
      Timer? timer;
      var started = false;
      final cancellable = LxSourceRuntimeV3(sandbox: sandbox, dio: dio);
      cancellable.enablePlaybackTiming((stage, fields) {
        if (stage == 'musicUrl.begin' && !started) {
          started = true;
          timer = Timer(
            const Duration(milliseconds: 100),
            () => token.cancel('acceptance'),
          );
        }
      });
      try {
        await _expectError(
          'cancelled',
          () => cancellable.resolve(
            _config(_waitingScript, {
              'tx': ['128k'],
            }),
            _request(PlatformType.qq),
            cancelToken: token,
          ),
        );
        _require(started, 'cancel_before_resolution');
      } finally {
        timer?.cancel();
      }
      // 已关闭/不存在的会话还要经过真实 MethodChannel 保留 cancelled。
      await _expectError(
        'cancelled',
        () => sandbox.evaluate('ios-acceptance-closed-session', "'unused'"),
      );
      final recovered = await engine.inspect(_fixtureScript);
      _require(
        jsonEncode(recovered) == jsonEncode(sources),
        'recovery_mismatch',
      );
    });
    // 给已取消操作的迟到回调一次事件循环，未处理错误不得被当成成功。
    await Future<void>.delayed(const Duration(milliseconds: 100));
    _finish();
  } catch (error) {
    _finish(error: error);
  } finally {
    dio.close(force: true);
  }
}

LxSourceConfig _config(String script, Map<String, List<String>> sources) =>
    LxSourceConfig(
      name: 'LukMusic iOS 验收',
      version: '1',
      origin: Uri.parse('https://fixture.invalid/runtime.js'),
      script: script,
      sha256: crypto.sha256.convert(utf8.encode(script)).toString(),
      sources: sources,
    );

CustomSourceRequest _request(PlatformType platform) {
  final key = lxPlatformV3(platform);
  return CustomSourceRequest(
    requestId: 'ios-acceptance-$key',
    platform: platform,
    song: Song(
      id: 'fixture-$key',
      platform: platform,
      name: '薄荷音符',
      artists: const [],
      duration: const Duration(seconds: 123),
      albumId: 'fixture-album',
    ),
    quality: AudioLevel.low,
    purpose: CustomSourcePurpose.play,
  );
}

Future<void> _expectError(
  String code,
  Future<Object?> Function() action,
) async {
  try {
    await action();
  } on LxSourceException catch (error) {
    _require(error.code == code, 'expected_${code}_got_${error.code}');
    return;
  }
  throw _GateFailure('missing_$code');
}

void _require(bool condition, String reason) {
  if (!condition) throw _GateFailure(reason);
}

class _GateFailure implements Exception {
  const _GateFailure(this.reason);
  final String reason;
}

class _FixtureAdapter implements HttpClientAdapter {
  final finished = <String>[];
  var initializations = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final uri = options.uri;
    if (options.method == 'GET' &&
        uri == Uri.parse('https://fixture.invalid/initialize')) {
      initializations++;
      await Future<void>.delayed(const Duration(milliseconds: 5));
      return ResponseBody.fromString(
        jsonEncode({'stage': 'initialized'}),
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json; charset=utf-8'],
        },
      );
    }
    _require(
      options.method == 'GET' &&
          uri.scheme == 'https' &&
          uri.host == 'fixture.invalid' &&
          uri.path == '/resolve',
      'unexpected_http_request',
    );
    final lane = uri.queryParameters['lane'];
    _require(lane == 'first' || lane == 'second', 'unexpected_http_lane');
    await Future<void>.delayed(
      Duration(milliseconds: lane == 'first' ? 60 : 5),
    );
    finished.add(lane!);
    final platform = uri.queryParameters['platform'];
    final song = uri.queryParameters['song'];
    final quality = uri.queryParameters['quality'];
    return ResponseBody.fromString(
      jsonEncode({
        'lane': lane,
        'url': 'https://fixture.invalid/audio/$platform/$song/$quality.mp3',
      }),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json; charset=utf-8'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

const _waitingScript = r'''
lx.on('request', () => new Promise(() => {}));
lx.send('inited', {sources:{tx:{type:'music',actions:['musicUrl'],qualitys:['128k']}}});
''';

// 必须经真实 WK 的请求队列、Dart HTTP 桥和 JS 回调后才能声明 ready。
const _initializationHttpScript = r'''
lx.on('request', () => 'https://fixture.invalid/unused.mp3');
lx.request('https://fixture.invalid/initialize', (error, response, body) => {
  if (error) throw error;
  if (response.statusCode !== 200 || body.stage !== 'initialized' ||
      JSON.parse(response.raw.toString('utf8')).stage !== 'initialized') {
    throw Error('initialization response mismatch');
  }
  lx.send('inited', {sources:{tx:{type:'music',actions:['musicUrl'],qualitys:['128k']}}});
});
''';

const _fixtureScript = r'''
// @name LukMusic iOS runtime gate
// LUKMUSIC_FIXTURE_V1
const assertGate = (ok, reason) => { if (!ok) throw Error(reason); };
assertGate(lx.env === 'mobile' && lx.version === '2.0.0', 'environment');
assertGate(lx.currentScriptInfo.name === 'LukMusic iOS runtime gate', 'script metadata');
assertGate(lx.currentScriptInfo.rawScript.includes('LUKMUSIC_FIXTURE_V1'), 'raw script');
lx.on('request', async request => {
  assertGate(request.action === 'musicUrl', 'action');
  const info = request.info.musicInfo;
  assertGate(info.name === '薄荷音符' && info.interval === 123, 'song metadata');
  const buffer = lx.utils.buffer;
  const text = 'LukMusic·薄荷音符';
  const bytes = buffer.from(text, 'utf8');
  assertGate(buffer.from(bytes.toString('base64'), 'base64').toString('utf8') === text, 'buffer');
  assertGate(lx.utils.crypto.md5('abc') === '900150983cd24fb0d6963f7d28e17f72', 'md5');
  // NIST SP 800-38A 的 AES-128-CTR 首块向量。
  const encrypted = lx.utils.crypto.aesEncrypt(
    buffer.from('6bc1bee22e409f96e93d7e117393172a', 'hex'), 'aes-128-ctr',
    buffer.from('2b7e151628aed2a6abf7158809cf4f3c', 'hex'),
    buffer.from('f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff', 'hex'));
  assertGate(encrypted.toString('hex') === '874d6191b620e3261bef6864990db6ce', 'aes');
  assertGate(lx.utils.crypto.randomBytes(32).length === 32, 'random bytes');
  const packed = await lx.utils.zlib.deflate(bytes);
  const unpacked = await lx.utils.zlib.inflate(packed);
  assertGate(unpacked.toString('utf8') === text, 'zlib');
  const song = request.source === 'kg' ? info.hash : info.songmid;
  assertGate(song === 'fixture-' + request.source, 'platform metadata');
  const lookup = lane => new Promise((resolve, reject) => {
    const url = 'https://fixture.invalid/resolve?lane=' + lane
      + '&platform=' + request.source + '&song=' + encodeURIComponent(song)
      + '&quality=' + request.info.type;
    lx.request(url, (error, response, body) => {
      if (error) { reject(error); return; }
      try {
        assertGate(response.statusCode === 200 && body.lane === lane, 'http response');
        assertGate(JSON.parse(response.raw.toString('utf8')).lane === lane, 'raw response');
        resolve(body.url);
      } catch (failure) { reject(failure); }
    });
  });
  const results = await Promise.all([lookup('first'), lookup('second')]);
  assertGate(results[0] === results[1], 'concurrent responses');
  return results[0];
});
Promise.resolve().then(() => setTimeout(() => lx.send('inited', {
  sources: Object.fromEntries(['tx','wy','kg'].map(key => [key, {
    type:'music', actions:['musicUrl'], qualitys:['128k','320k','128k','unsupported']
  }]))
}), 1));
''';
