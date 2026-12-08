import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/l10n/video_strings.dart';
import 'package:mconnect/video_app/built_in/catalog.dart';
import 'package:mconnect/video_app/built_in/fixed_importer.dart';
import 'package:mconnect/video_app/custom_source/custom_source_models.dart';
import 'package:mconnect/video_app/lx_source/lx_diagnostics.dart';
import 'package:mconnect/video_app/lx_source/lx_runtime.dart';
import 'package:mconnect/video_app/lx_source/lx_runtime_v3.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';

// 正式诊断门：阶段可区分、敏感值不记录，原错误/取消/摘要契约保持一致。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final script = utf8.encode('fixture source');
  final entry = IkCatalogEntry(
    sourceKey: 'pdone:fixture',
    displayName: '固定验收源',
    path: 'fixture/1.js',
    byteLength: script.length,
    contentSha256: sha256.convert(script).toString(),
    autoPolicy: 'prepare',
    licenseEvidence: 'fixture',
    licenseNote: '正式确定性场景，不访问外部音源',
  );
  final catalog = IkSourceCatalog(
    catalogVersion: 1,
    commit: 'a' * 40,
    entries: [entry],
  );

  test('失败地址与备用成功分别记录，初始化只在摘要一致后运行', () async {
    final events = <(String, Map<String, Object?>)>[];
    final engine = _Engine();
    final importer =
        IkFixedSourceImporter(
          engine: engine,
          fetch: (uri, _) async {
            if (uri.host == 'raw.githubusercontent.com') {
              throw DioException(
                requestOptions: RequestOptions(
                  path: 'https://example.invalid/private?token=must-not-log',
                ),
                type: DioExceptionType.connectionError,
                error: const HandshakeException('private credentials'),
              );
            }
            return script;
          },
        )..enablePreparationDiagnostics((event, fields) {
          events.add((event, fields));
        });
    addTearDown(importer.dispose);
    final config = await importer.prepare(catalog, entry, CancelToken());
    expect(config.enabled, isTrue);
    expect(engine.inspections, 1);
    final failure = events
        .firstWhere((event) => event.$1 == 'catalog.download.failed')
        .$2;
    expect(failure['phase'], 'download');
    expect(failure['host'], 'raw.githubusercontent.com');
    expect(failure['dioType'], 'connectionError');
    expect(failure['errorKind'], 'tlsHandshake');
    expect(events.last.$1, 'catalog.prepare.ready');
    expect(events.last.$2['phase'], 'initialize');
    expect('$events', isNot(contains('must-not-log')));
    expect('$events', isNot(contains('credentials')));
    expect('$events', isNot(contains('fixture source')));
  });

  test('下载成功后初始化网络失败单独归入初始化阶段', () async {
    final events = <(String, Map<String, Object?>)>[];
    final importer =
        IkFixedSourceImporter(
          engine: _Engine(
            failure: const LxSourceException('network', 'secret'),
          ),
          fetch: (_, _) async => script,
        )..enablePreparationDiagnostics((event, fields) {
          events.add((event, fields));
        });
    addTearDown(importer.dispose);
    await expectLater(
      importer.prepare(catalog, entry, CancelToken()),
      throwsA(
        isA<LxSourceException>().having((e) => e.code, 'code', 'network'),
      ),
    );
    expect(events.last.$1, 'catalog.prepare.failed');
    expect(events.last.$2['phase'], 'initialize');
    expect(events.last.$2['errorCode'], 'network');
    expect('$events', isNot(contains('secret')));
  });

  for (final status in [503, 429]) {
    test('下载 HTTP $status 保留状态码与原备用/限流行为', () async {
      final events = <(String, Map<String, Object?>)>[];
      final requests = <String>[];
      final engine = _Engine();
      final dio = Dio()
        ..httpClientAdapter = _ResponseAdapter((options) {
          requests.add(options.uri.host);
          return options.uri.host == 'raw.githubusercontent.com'
              ? ResponseBody.fromString('secret upstream response', status)
              : ResponseBody.fromBytes(script, 200);
        });
      final importer = IkFixedSourceImporter(engine: engine, dio: dio)
        ..enablePreparationDiagnostics((event, fields) {
          events.add((event, fields));
        });
      addTearDown(importer.dispose);
      if (status == 429) {
        await expectLater(
          importer.prepare(catalog, entry, CancelToken()),
          throwsA(
            isA<LxSourceException>().having(
              (e) => e.code,
              'code',
              'rateLimited',
            ),
          ),
        );
        expect(requests, ['raw.githubusercontent.com']);
        expect(engine.inspections, 0);
      } else {
        await importer.prepare(catalog, entry, CancelToken());
        expect(requests, ['raw.githubusercontent.com', 'fastly.jsdelivr.net']);
        expect(engine.inspections, 1);
      }
      expect(events.firstWhere((e) => e.$1 == 'catalog.download.response').$2, {
        'sourceKey': entry.sourceKey,
        'phase': 'download',
        'host': 'raw.githubusercontent.com',
        'httpStatus': status,
      });
      expect('$events', isNot(contains('secret upstream response')));
    });
  }

  test('下载 DNS 与 TLS 底层错误分别保留，最终错误仍为 network', () async {
    final events = <(String, Map<String, Object?>)>[];
    final engine = _Engine();
    final importer =
        IkFixedSourceImporter(
          engine: engine,
          fetch: (uri, _) async => throw DioException(
            requestOptions: RequestOptions(path: uri.toString()),
            type: DioExceptionType.connectionError,
            error: uri.host == 'raw.githubusercontent.com'
                ? const SocketException(
                    'secret DNS',
                    osError: OSError('private', 8),
                  )
                : const HandshakeException('secret TLS'),
          ),
        )..enablePreparationDiagnostics((event, fields) {
          events.add((event, fields));
        });
    addTearDown(importer.dispose);
    await expectLater(
      importer.prepare(catalog, entry, CancelToken()),
      throwsA(
        isA<LxSourceException>().having((e) => e.code, 'code', 'network'),
      ),
    );
    final failures = events
        .where((e) => e.$1 == 'catalog.download.failed')
        .toList();
    expect(failures.map((e) => e.$2['errorKind']), ['socket', 'tlsHandshake']);
    expect(failures.first.$2['osCode'], 8);
    expect(engine.inspections, 0);
    expect('$events', isNot(contains('secret')));
  });

  test('摘要失败两地址均留下证据，禁止执行脚本', () async {
    final events = <(String, Map<String, Object?>)>[];
    final engine = _Engine();
    final importer =
        IkFixedSourceImporter(
          engine: engine,
          fetch: (_, _) async => utf8.encode('wrong'),
        )..enablePreparationDiagnostics((event, fields) {
          events.add((event, fields));
        });
    addTearDown(importer.dispose);
    await expectLater(
      importer.prepare(catalog, entry, CancelToken()),
      throwsA(
        isA<LxSourceException>().having((e) => e.code, 'code', 'integrity'),
      ),
    );
    expect(engine.inspections, 0);
    expect(
      events.where((event) => event.$1 == 'catalog.download.failed'),
      hasLength(2),
    );
    expect(events.last.$2['phase'], 'download');
  });

  test('诊断回调抛错不影响旧成功与取消契约', () async {
    final engine = _Engine();
    final importer = IkFixedSourceImporter(
      engine: engine,
      fetch: (_, _) async => script,
    )..enablePreparationDiagnostics((_, _) => throw StateError('log failed'));
    addTearDown(importer.dispose);
    expect((await importer.prepare(catalog, entry, CancelToken())).sources, {
      'tx': ['128k'],
    });
    final cancelled = CancelToken()..cancel();
    await expectLater(
      importer.prepare(catalog, entry, cancelled),
      throwsA(
        isA<LxSourceException>().having((e) => e.code, 'code', 'cancelled'),
      ),
    );
    expect(engine.inspections, 1);
  });

  test('下载体超过原1MiB上限立即终止，不尝试备用地址或初始化', () async {
    final events = <(String, Map<String, Object?>)>[];
    final engine = _Engine();
    var calls = 0;
    final dio = Dio()
      ..httpClientAdapter = _ResponseAdapter((_) {
        calls++;
        return ResponseBody.fromBytes(Uint8List(1024 * 1024 + 1), 200);
      });
    final importer = IkFixedSourceImporter(engine: engine, dio: dio)
      ..enablePreparationDiagnostics((event, fields) {
        events.add((event, fields));
      });
    addTearDown(importer.dispose);
    await expectLater(
      importer.prepare(catalog, entry, CancelToken()),
      throwsA(isA<LxSourceException>().having((e) => e.code, 'code', 'size')),
    );
    expect(calls, 1);
    expect(engine.inspections, 0);
    expect(events.last.$2['errorCode'], 'size');
  });

  test('下载过程中取消会结束并保留 cancelled，不执行初始化', () async {
    final started = Completer<void>();
    final events = <(String, Map<String, Object?>)>[];
    final engine = _Engine();
    final importer =
        IkFixedSourceImporter(
          engine: engine,
          fetch: (_, token) async {
            started.complete();
            await token.whenCancel;
            return script;
          },
        )..enablePreparationDiagnostics((event, fields) {
          events.add((event, fields));
        });
    addTearDown(importer.dispose);
    final token = CancelToken();
    final pending = expectLater(
      importer.prepare(catalog, entry, token),
      throwsA(
        isA<LxSourceException>().having((e) => e.code, 'code', 'cancelled'),
      ),
    );
    await started.future;
    token.cancel();
    await pending;
    expect(engine.inspections, 0);
    expect(events.last.$2['errorCode'], 'cancelled');
  });

  test('运行时网络日志区分初始化 HTTP，且不记录URL查询/请求头/错误文本', () async {
    final events = <(String, Map<String, Object?>)>[];
    final sandbox = _HttpSandbox(
      'https://api.example.invalid/init?token=secret',
    );
    final dio = Dio()..httpClientAdapter = _FailedAdapter();
    addTearDown(() => dio.close(force: true));
    final runtime = LxSourceRuntimeV3(sandbox: sandbox, vendors: '', dio: dio)
      ..enableNetworkDiagnostics((event, fields) {
        events.add((event, fields));
      });
    await expectLater(
      runtime.inspect('fixture'),
      throwsA(
        isA<LxSourceException>().having((e) => e.code, 'code', 'network'),
      ),
    );
    final failure = events
        .firstWhere((event) => event.$1 == 'runtime.http.failed')
        .$2;
    expect(failure['phase'], 'initialize');
    expect(failure['host'], 'api.example.invalid');
    expect(failure['dioType'], 'connectionError');
    expect(failure['errorKind'], 'socket');
    expect(failure['osCode'], 8);
    expect('$events', isNot(contains('secret')));
    expect('$events', isNot(contains('Authorization')));
    expect(sandbox.closed, isTrue);
  });

  test('初始化 HTTP 地址拒绝保持原 network 分类并给出明确阶段', () async {
    final events = <(String, Map<String, Object?>)>[];
    final dio = Dio()..httpClientAdapter = _FailedAdapter();
    addTearDown(() => dio.close(force: true));
    final runtime =
        LxSourceRuntimeV3(
          sandbox: _HttpSandbox('http://api.example.invalid/init?token=secret'),
          vendors: '',
          dio: dio,
        )..enableNetworkDiagnostics((event, fields) {
          events.add((event, fields));
        });
    await expectLater(
      runtime.inspect('fixture'),
      throwsA(
        isA<LxSourceException>().having((e) => e.code, 'code', 'network'),
      ),
    );
    expect(events.single.$1, 'runtime.http.rejected');
    expect(events.single.$2['reason'], 'https_required');
    expect(events.single.$2['phase'], 'initialize');
  });

  test('初始化成功日志只保留状态与字节数，关闭诊断仍得到同一能力', () async {
    final events = <(String, Map<String, Object?>)>[];
    for (final enabled in [false, true]) {
      final dio = Dio()
        ..httpClientAdapter = _ResponseAdapter(
          (_) => ResponseBody.fromString('{"token":"secret"}', 200),
        );
      addTearDown(() => dio.close(force: true));
      final runtime = LxSourceRuntimeV3(
        sandbox: _HttpSandbox(
          'https://api.example.invalid/init',
          success: true,
        ),
        vendors: '',
        dio: dio,
      );
      if (enabled) {
        runtime.enableNetworkDiagnostics((event, fields) {
          events.add((event, fields));
        });
      }
      expect(await runtime.inspect('fixture'), {
        'tx': ['128k'],
      });
    }
    expect(events.map((e) => e.$1), [
      'runtime.http.begin',
      'runtime.http.completed',
    ]);
    expect(events.last.$2['httpStatus'], 200);
    expect(events.last.$2['bytes'], 18);
    expect('$events', isNot(contains('secret')));
  });

  test('取流 HTTP 日志归入 musicUrl，原成功URL不进入诊断', () async {
    final events = <(String, Map<String, Object?>)>[];
    final dio = Dio()
      ..httpClientAdapter = _ResponseAdapter(
        (_) => ResponseBody.fromString('secret result', 200),
      );
    addTearDown(() => dio.close(force: true));
    final runtime =
        LxSourceRuntimeV3(
          sandbox: _HttpSandbox(
            'https://api.example.invalid/play?token=secret',
            success: true,
            queueAfterResolve: true,
          ),
          vendors: '',
          dio: dio,
        )..enableNetworkDiagnostics((event, fields) {
          events.add((event, fields));
        });
    final result = await runtime.resolve(
      LxSourceConfig(
        name: 'fixture',
        version: '1',
        origin: Uri.https('fixture.invalid'),
        script: 'fixture',
        sha256: '',
        sources: const {
          'tx': ['128k'],
        },
      ),
      CustomSourceRequest(
        requestId: 'fixture',
        platform: PlatformType.qq,
        song: Song(
          id: 'fixture',
          platform: PlatformType.qq,
          name: 'fixture',
          artists: const [],
        ),
        quality: AudioLevel.low,
        purpose: CustomSourcePurpose.play,
      ),
    );
    expect(result, 'https://media.example.invalid/audio?token=secret');
    expect(events, hasLength(2));
    expect(events.every((e) => e.$2['phase'] == 'musicUrl'), isTrue);
    expect('$events', isNot(contains('secret')));
    expect('$events', isNot(contains('media.example.invalid')));
  });

  for (final rejection in [
    'unsupported_request',
    'request_size',
    'response_size',
  ]) {
    test('运行时 $rejection 仍按原边界拒绝，阶段与类别可诊断', () async {
      final events = <(String, Map<String, Object?>)>[];
      var calls = 0;
      final dio = Dio()
        ..httpClientAdapter = _ResponseAdapter((_) {
          calls++;
          return ResponseBody.fromBytes(Uint8List(512 * 1024 + 1), 200);
        });
      addTearDown(() => dio.close(force: true));
      final runtime =
          LxSourceRuntimeV3(
            sandbox: _HttpSandbox(
              'https://api.example.invalid/init',
              options: {
                if (rejection == 'unsupported_request') 'method': 'DELETE',
                if (rejection == 'request_size') 'body': 'x' * 65537,
              },
            ),
            vendors: '',
            dio: dio,
          )..enableNetworkDiagnostics((event, fields) {
            events.add((event, fields));
          });
      await expectLater(
        runtime.inspect('fixture'),
        throwsA(
          isA<LxSourceException>().having((e) => e.code, 'code', 'network'),
        ),
      );
      final failure = events.last;
      expect(failure.$1, 'runtime.http.rejected');
      expect(failure.$2['reason'], rejection);
      expect(failure.$2['phase'], 'initialize');
      expect(calls, rejection == 'response_size' ? 1 : 0);
    });
  }

  test('未知异常与音源消息不得进入诊断字段', () {
    expect(lxDiagnosticFailure(StateError('secret')), {'errorKind': 'unknown'});
    expect(
      lxDiagnosticFailure(const LxSourceException('https://secret', 'token')),
      {'errorKind': 'source', 'errorCode': 'unknown'},
    );
  });

  test('下载连接前的地址拒绝可诊断，原 network 分类及隐私边界保留', () {
    expect(
      lxDiagnosticFailure(
        const LxSourceException('network', VideoStrings.lxPrivateNetwork),
      ),
      {
        'errorKind': 'source',
        'errorCode': 'network',
        'reason': 'non_public_dns',
      },
    );
    expect(
      lxDiagnosticFailure(
        const LxSourceException('network', VideoStrings.lxInvalidLink),
      ),
      {
        'errorKind': 'source',
        'errorCode': 'network',
        'reason': 'invalid_connection_uri',
      },
    );
    expect(
      lxDiagnosticFailure(
        const LxSourceException('network', 'secret private address'),
      ),
      {'errorKind': 'source', 'errorCode': 'network'},
    );
  });
}

class _Engine implements LxSourceEngine {
  _Engine({this.failure});
  final LxSourceException? failure;
  int inspections = 0;

  @override
  Future<Map<String, List<String>>> inspect(
    String script, {
    CancelToken? cancelToken,
  }) async {
    inspections++;
    if (failure case final error?) throw error;
    return {
      'tx': ['128k'],
    };
  }

  @override
  Future<String> resolve(
    LxSourceConfig config,
    CustomSourceRequest request, {
    CancelToken? cancelToken,
  }) => throw UnimplementedError();
}

class _HttpSandbox implements LxSandbox {
  _HttpSandbox(
    this.url, {
    this.success = false,
    this.queueAfterResolve = false,
    this.options = const {
      'headers': {'Authorization': 'secret'},
    },
  });
  final String url;
  final bool success, queueAfterResolve;
  final Map<String, dynamic> options;
  bool queued = false;
  bool responded = false;
  bool closed = false;
  bool resolving = false;
  static const sources = {
    'tx': {
      'type': 'music',
      'actions': ['musicUrl'],
      'qualitys': ['128k'],
    },
  };

  @override
  Future<void> create(String id) async {}

  @override
  Future<String> evaluate(String id, String code) async {
    if (code.startsWith('__lxHost.response(')) responded = true;
    if (code.startsWith('__lxHost.resolve(')) resolving = true;
    if (code != '__lxHost.drain()') return 'ok';
    if (queueAfterResolve && !resolving) {
      return jsonEncode({'ready': true, 'sources': sources});
    }
    if (responded) {
      return jsonEncode(
        success
            ? {
                'ready': true,
                'sources': sources,
                if (resolving) ...{
                  'done': true,
                  'result': 'https://media.example.invalid/audio?token=secret',
                },
              }
            : {'error': 'source failed'},
      );
    }
    if (queued) return '{}';
    queued = true;
    return jsonEncode({
      'queue': [
        {'id': 1, 'url': url, 'options': options},
      ],
    });
  }

  @override
  Future<void> close(String id) async {
    closed = true;
  }
}

class _ResponseAdapter implements HttpClientAdapter {
  _ResponseAdapter(this.response);
  final ResponseBody Function(RequestOptions) response;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => response(options);

  @override
  void close({bool force = false}) {}
}

class _FailedAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => throw DioException(
    requestOptions: options,
    type: DioExceptionType.connectionError,
    error: const SocketException(
      'secret host and token',
      osError: OSError('private', 8),
    ),
  );

  @override
  void close({bool force = false}) {}
}
