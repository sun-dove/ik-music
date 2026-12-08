import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import 'package:mconnect/video_app/built_in/catalog.dart';
import 'package:mconnect/video_app/built_in/fixed_importer.dart';
import 'package:mconnect/video_app/ios/ios_lx_sandbox.dart';
import 'package:mconnect/video_app/lx_source/lx_diagnostics.dart';
import 'package:mconnect/video_app/lx_source/lx_http.dart';
import 'package:mconnect/video_app/lx_source/lx_runtime_v3.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';

// 正式联网报告：逐项运行固定目录，不写入用户音源或脚本。
// 此门报告当次外部可用性；单个上游失败不等于确定性运行时门失败。
final _status = ValueNotifier<String>('正在读取固定音源目录');
final _results = <Map<String, Object?>>[];
var _reported = false;
var _prepareExpected = 0;
var _total = 0;

void main() {
  runZonedGuarded(() {
    final binding = WidgetsFlutterBinding.ensureInitialized();
    runApp(
      MaterialApp(
        title: 'LukMusic iOS 音源联网报告',
        home: Scaffold(
          appBar: AppBar(title: const Text('LukMusic iOS 音源联网报告')),
          body: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ValueListenableBuilder<String>(
                valueListenable: _status,
                builder: (context, value, child) => Text(value),
              ),
            ),
          ),
        ),
      ),
    );
    binding.addPostFrameCallback((_) => unawaited(_run()));
  }, (error, stack) => _finish(error: error));
}

void _record(String kind, Map<String, Object?> fields) {
  // 仅记录固定目录标识、主机、阶段、数量和类别，不记录 URL、脚本或异常文本。
  // ignore: avoid_print
  print('LUKMUSIC_IOS_NETWORK_$kind=${jsonEncode(fields)}');
}

void _finish({Object? error}) {
  if (_reported) return;
  _reported = true;
  final ready = _results.where((e) => e['status'] == 'ready').length;
  final failed = _results.where((e) => e['status'] == 'failed').length;
  final metadataOnly = _results
      .where((e) => e['status'] == 'metadataOnly')
      .length;
  final complete =
      error == null &&
      _results.length == _total &&
      ready + failed == _prepareExpected &&
      _prepareExpected > 0;
  final pass = complete && failed == 0;
  _record('SUMMARY', {
    'complete': complete,
    'total': _total,
    'prepareExpected': _prepareExpected,
    'attempted': ready + failed,
    'ready': ready,
    'failed': failed,
    'metadataOnly': metadataOnly,
    if (error != null) ...lxDiagnosticFailure(error),
  });
  _status.value = [
    complete ? '全部目录条目已报告。' : '报告未完成，请查看诊断。',
    '准备成功 $ready，准备失败 $failed，仅元数据 $metadataOnly。',
    '这是真实网络当次结果；未验证歌曲取流、实际有声或后台播放。',
    '',
    ..._results.map(
      (e) =>
          '${e['sourceKey']}：${e['status']}'
          '${e['errorCode'] == null ? '' : ' / ${e['errorCode']}'}',
    ),
  ].join('\n');
  // PASS 只表示所有允许准备的条目本次均成功；metadataOnly 不计入成功。
  // ignore: avoid_print
  print(
    pass
        ? 'LUKMUSIC_IOS_NETWORK_GATE=PASS'
        : 'LUKMUSIC_IOS_NETWORK_GATE=FAIL:${complete ? 'source_unavailable' : 'report_incomplete'}',
  );
}

Future<void> _run() async {
  try {
    if (!Platform.isIOS) {
      throw const LxSourceException('unsupported', 'ios_required');
    }
    final catalog = await IkSourceCatalog.load();
    _total = catalog.entries.length;
    _prepareExpected = catalog.entries
        .where((e) => e.autoPolicy == 'prepare')
        .length;
    _record('CATALOG', {
      'catalogVersion': catalog.catalogVersion,
      'commit': catalog.commit,
      'total': _total,
      'prepareExpected': _prepareExpected,
    });
    for (final entry in catalog.entries) {
      if (_reported) return;
      _status.value =
          '正在检查 ${_results.length + 1}/$_total\n${entry.displayName}';
      if (entry.autoPolicy == 'metadataOnly') {
        final result = <String, Object?>{
          'sourceKey': entry.sourceKey,
          'status': 'metadataOnly',
        };
        _results.add(result);
        _record('ENTRY', result);
        continue;
      }
      var phase = 'download';
      void diagnostic(String event, Map<String, Object?> fields) {
        if (fields['phase'] case final String value) phase = value;
        _record('EVENT', {
          'sourceKey': entry.sourceKey,
          'event': event,
          ...fields,
        });
      }

      // 每项独立实例，取消后的迟到诊断仍绑定原 sourceKey。
      final dio = createLxDio();
      final engine = LxSourceRuntimeV3(sandbox: const IosLxSandbox(), dio: dio)
        ..enableNetworkDiagnostics(diagnostic);
      final importer = IkFixedSourceImporter(engine: engine)
        ..enablePreparationDiagnostics(diagnostic);
      final token = CancelToken();
      final clock = Stopwatch()..start();
      late final Map<String, Object?> result;
      try {
        final prepared = await importer.prepare(catalog, entry, token);
        result = {
          'sourceKey': entry.sourceKey,
          'status': 'ready',
          'platforms': prepared.sources.keys.toList(),
          'elapsedMs': clock.elapsedMilliseconds,
        };
      } catch (error) {
        result = {
          'sourceKey': entry.sourceKey,
          'status': 'failed',
          'phase': phase,
          ...lxDiagnosticFailure(error),
          'elapsedMs': clock.elapsedMilliseconds,
        };
      } finally {
        token.cancel();
        importer.dispose();
        dio.close(force: true);
      }
      _results.add(result);
      _record('ENTRY', result);
    }
    _finish();
  } catch (error) {
    _finish(error: error);
  }
}
