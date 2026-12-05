import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/l10n/video_strings.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/custom_source/custom_source_models.dart';
import 'package:mconnect/video_app/lx_source/lx_runtime.dart';
import 'package:mconnect/video_app/lx_source/lx_runtime_v3.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';
import 'package:mconnect/video_app/windows/ik_serialized_windows_lx_sandbox.dart';

LxSandbox _underTest(LxSandbox delegate) =>
    IkSerializedWindowsLxSandbox(delegate);

const _limit = Duration(seconds: 3);
const _publicScript = '''
lx.on(lx.EVENT_NAMES.request, ({info}) => new Promise((resolve, reject) => {
  lx.request('https://fixture.example/play/' + info.musicInfo.songmid,
    {method:'GET'}, (error, response, body) => {
      if (error || response.statusCode !== 200) reject(Error('fixture denied'));
      else resolve(body.url);
    });
}));
lx.send(lx.EVENT_NAMES.inited, {sources:{tx:{
  type:'music', actions:['musicUrl'], qualitys:['128k']
}}});
''';

final _config = LxSourceConfig(
  name: '公开人工并发门',
  version: '1',
  origin: Uri.parse('https://fixture.example/source.js'),
  script: _publicScript,
  sha256: 'public-fixture',
  sources: const {
    'tx': ['128k'],
  },
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('R1 真实V3的HTTP回调与下一次drain重叠时仍成功，同曲重播无旧脚本错误', () async {
    final gates = [_ResponseGate(), _ResponseGate()];
    final fixture = _RuntimeFixture(gates: gates);
    addTearDown(fixture.dispose);
    for (final gate in gates) {
      final operation = fixture.resolve('same-song');
      await gate.entered.future.timeout(_limit);
      await gate.drainRequested.future.timeout(_limit);
      gate.resume();
      final result = await operation.timeout(_limit);
      await fixture.sandbox.settle();
      expect(fixture.host.overlaps, 0, reason: '直通会在真实runtime调度中触发sinkBound');
      expect(result.error, isNull, reason: '不能把并发冲突显示为旧脚本不兼容错误');
      expect(result.value, 'https://media.example/same-song.mp3');
    }
    expect(fixture.host.created.toSet(), hasLength(2));
    expect(fixture.host.closed.toSet(), fixture.host.created.toSet());
    expect(fixture.host.delivered, ['same-song', 'same-song']);
    expect(fixture.adapter.requests, ['same-song', 'same-song']);
  });

  for (final reason in ['取消播放', '暂停播放']) {
    test('R2 $reason撤销已入队drain，关闭释放回调且没有迟到交付', () async {
      final gate = _ResponseGate();
      final fixture = _RuntimeFixture(gates: [gate]);
      addTearDown(fixture.dispose);
      final token = CancelToken();
      final operation = fixture.resolve('cancelled-song', token: token);
      await gate.entered.future.timeout(_limit);
      await gate.drainRequested.future.timeout(_limit);
      token.cancel(reason);
      final result = await operation.timeout(_limit);
      await gate.exited.future.timeout(_limit);
      await fixture.sandbox.settle();
      expect(fixture.host.overlaps, 0);
      expect(result.value, isNull);
      expect(
        result.error,
        isA<LxSourceException>().having(
          (error) => error.code,
          '取消类别',
          'cancelled',
        ),
      );
      expect(fixture.host.delivered, isEmpty);
      expect(fixture.host.callsAfterClose, 0);
      final resumed = await fixture.resolve('resumed-song').timeout(_limit);
      await fixture.sandbox.settle();
      expect(resumed.error, isNull);
      expect(resumed.value, 'https://media.example/resumed-song.mp3');
      expect(fixture.host.delivered, ['resumed-song']);
      expect(fixture.host.created.toSet(), hasLength(2));
      expect(fixture.host.closed.toSet(), fixture.host.created.toSet());
    });
  }

  test('R3 同一引擎的独立session不互相阻塞或取消', () async {
    final gate = _ResponseGate();
    final fixture = _RuntimeFixture(gates: [gate]);
    addTearDown(fixture.dispose);
    final first = fixture.resolve('held-song');
    await gate.entered.future.timeout(_limit);
    final second = await fixture.resolve('independent-song').timeout(_limit);
    expect(second.error, isNull);
    expect(second.value, 'https://media.example/independent-song.mp3');
    expect(
      gate.released.isCompleted,
      isFalse,
      reason: '独立session无需等另一个session释放',
    );
    await gate.drainRequested.future.timeout(_limit);
    gate.resume();
    final firstResult = await first.timeout(_limit);
    await fixture.sandbox.settle();
    expect(fixture.host.overlaps, 0);
    expect(firstResult.error, isNull);
    expect(firstResult.value, 'https://media.example/held-song.mp3');
    expect(fixture.host.delivered, ['independent-song', 'held-song']);
    expect(fixture.host.created.toSet(), hasLength(2));
    expect(fixture.host.closed.toSet(), fixture.host.created.toSet());
  });

  test('R4 当前请求HTTP失败不伪装成功，下一次独立session正常恢复', () async {
    final fixture = _RuntimeFixture(statuses: [503, 200]);
    addTearDown(fixture.dispose);
    final failed = await fixture.resolve('failed-song').timeout(_limit);
    expect(failed.value, isNull);
    expect(
      failed.error,
      isA<LxSourceException>().having(
        (error) => error.code,
        '真实取流失败',
        'resolve',
      ),
    );
    expect(
      (failed.error! as LxSourceException).message,
      isNot(VideoStrings.lxScriptFailed),
    );
    final recovered = await fixture.resolve('recovered-song').timeout(_limit);
    await fixture.sandbox.settle();
    expect(recovered.error, isNull);
    expect(recovered.value, 'https://media.example/recovered-song.mp3');
    expect(fixture.host.overlaps, 0);
    expect(fixture.host.created.toSet(), hasLength(2));
    expect(fixture.host.closed.toSet(), fixture.host.created.toSet());
    expect(fixture.adapter.requests, ['failed-song', 'recovered-song']);
  });
}

class _RuntimeFixture {
  _RuntimeFixture({
    List<_ResponseGate> gates = const [],
    List<int> statuses = const [],
  }) {
    host = _SinkBoundarySandbox(gates);
    sandbox = _ObservedSandbox(_underTest(host), host);
    adapter = _FixtureHttpAdapter(statuses);
    dio = Dio()..httpClientAdapter = adapter;
    engine = LxSourceRuntimeV3(
      sandbox: sandbox,
      dio: dio,
      vendors: '',
      environment: 'desktop',
      timeout: _limit,
    );
  }

  late final _SinkBoundarySandbox host;
  late final _ObservedSandbox sandbox;
  late final _FixtureHttpAdapter adapter;
  late final Dio dio;
  late final LxSourceRuntimeV3 engine;
  final operations = <Future<_Outcome>>[];

  Future<_Outcome> resolve(String songId, {CancelToken? token}) {
    final operation = engine
        .resolve(
          _config,
          CustomSourceRequest(
            requestId: songId,
            platform: PlatformType.qq,
            song: Song(
              id: songId,
              platform: PlatformType.qq,
              name: '人工歌曲',
              artists: const [],
            ),
            quality: AudioLevel.low,
            purpose: CustomSourcePurpose.play,
          ),
          cancelToken: token,
        )
        .then(
          (value) => _Outcome(value: value),
          onError: (Object error, StackTrace stack) => _Outcome(error: error),
        );
    operations.add(operation);
    return operation;
  }

  Future<void> dispose() async {
    for (final gate in host.gates) {
      gate.resume();
    }
    await Future.wait(operations).timeout(const Duration(seconds: 5));
    await sandbox.settle();
    dio.close(force: true);
  }
}

class _Outcome {
  const _Outcome({this.value, this.error});
  final String? value;
  final Object? error;
}

class _ResponseGate {
  final entered = Completer<void>();
  final drainRequested = Completer<void>();
  final released = Completer<void>();
  final exited = Completer<void>();
  void resume() {
    if (!released.isCompleted) released.complete();
  }
}

class _ObservedSandbox implements LxSandbox {
  _ObservedSandbox(this.delegate, this.host);
  final LxSandbox delegate;
  final _SinkBoundarySandbox host;
  final pending = <Future<void>>[];
  final gates = <String, _ResponseGate?>{};

  @override
  Future<void> create(String id) {
    final index = gates.length;
    gates[id] = index < host.gates.length ? host.gates[index] : null;
    return delegate.create(id);
  }

  @override
  Future<void> close(String id) => delegate.close(id);
  @override
  Future<String> evaluate(String id, String code) {
    final result = delegate.evaluate(id, code);
    pending.add(
      result.then<void>((_) {}, onError: (Object error, StackTrace stack) {}),
    );
    final gate = gates[id];
    if (code == '__lxHost.drain()' &&
        gate != null &&
        gate.entered.isCompleted &&
        !gate.exited.isCompleted &&
        !gate.drainRequested.isCompleted) {
      gate.drainRequested.complete();
    }
    return result;
  }

  Future<void> settle() async {
    await Future.wait(pending).timeout(_limit);
  }
}

class _SinkBoundarySandbox implements LxSandbox {
  _SinkBoundarySandbox(this.gates);
  final List<_ResponseGate> gates;
  final sessions = <String, _Session>{};
  final created = <String>[];
  final closed = <String>[];
  final delivered = <String>[];
  int overlaps = 0;
  int callsAfterClose = 0;

  @override
  Future<void> create(String id) async {
    final index = created.length;
    created.add(id);
    sessions[id] = _Session(index < gates.length ? gates[index] : null);
  }

  @override
  Future<void> close(String id) async {
    final session = sessions[id];
    if (session == null || session.closed) return;
    session.closed = true;
    closed.add(id);
    session.gate?.resume();
  }

  @override
  Future<String> evaluate(String id, String code) async {
    final session = sessions[id];
    if (session == null || session.closed) {
      callsAfterClose++;
      throw const LxSourceException('cancelled', '人工沙箱已关闭');
    }
    if (session.busy) {
      overlaps++;
      throw StateError('StreamSink is bound to a stream');
    }
    session.busy = true;
    try {
      if (code.endsWith(';"loaded";')) {
        if (!code.contains(_publicScript)) {
          throw StateError('未收到公开人工脚本');
        }
        session.loaded = true;
      } else if (code.startsWith('__lxHost.resolve(')) {
        final request =
            jsonDecode(code.substring(17, code.lastIndexOf(');'))) as Map;
        final music = (request['info'] as Map)['musicInfo'] as Map;
        session.songId = music['songmid'] as String;
      } else if (code.startsWith('__lxHost.response(')) {
        final gate = session.gate;
        if (gate != null) {
          gate.entered.complete();
          try {
            await gate.released.future;
            if (session.closed) {
              throw const LxSourceException('cancelled', '人工沙箱已关闭');
            }
          } finally {
            gate.exited.complete();
          }
        }
        final response = jsonDecode(
          code.substring(code.indexOf(',') + 1, code.lastIndexOf(');')),
        ) as Map;
        delivered.add(session.songId!);
        if (response['error'] != null || response['statusCode'] != 200) {
          session.error = 'fixture denied';
        } else {
          session.result = (response['body'] as Map)['url'] as String;
        }
      } else if (code == '__lxHost.drain()') {
        final request = session.songId != null && !session.requested;
        if (request) session.requested = true;
        return jsonEncode({
          'ready': session.loaded,
          'sources': {
            'tx': {
              'type': 'music',
              'actions': ['musicUrl'],
              'qualitys': ['128k'],
            },
          },
          'queue': [
            if (request)
              {
                'id': 1,
                'url': 'https://fixture.example/play/${session.songId}',
                'options': {'method': 'GET'},
              },
          ],
          'done': session.result != null,
          'result': session.result,
          'error': session.error,
        });
      }
      return '';
    } finally {
      session.busy = false;
    }
  }
}

class _Session {
  _Session(this.gate);
  final _ResponseGate? gate;
  bool loaded = false, requested = false, busy = false, closed = false;
  String? songId, result, error;
}

class _FixtureHttpAdapter implements HttpClientAdapter {
  _FixtureHttpAdapter(this.statuses);
  final List<int> statuses;
  final requests = <String>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.uri.scheme != 'https' ||
        options.uri.host != 'fixture.example' ||
        options.method != 'GET') {
      throw StateError('人工门出现未声明请求');
    }
    final songId = options.uri.pathSegments.last;
    final index = requests.length;
    requests.add(songId);
    return ResponseBody.fromString(
      jsonEncode({'url': 'https://media.example/$songId.mp3'}),
      index < statuses.length ? statuses[index] : 200,
    );
  }

  @override
  void close({bool force = false}) {}
}
