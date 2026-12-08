import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';

import '../../l10n/video_strings.dart';
import 'lx_source.dart';

typedef LxDiagnosticSink = void Function(
  String event,
  Map<String, Object?> fields,
);

/// 只传递错误类别，不记录异常文本、URL、请求头、响应体或音源脚本。
Map<String, Object?> lxDiagnosticFailure(Object error) {
  if (error is DioException) {
    return {
      'dioType': error.type.name,
      if (error.response?.statusCode case final int status)
        'httpStatus': status,
      if (error.error case final Object cause)
        ...lxDiagnosticFailure(cause)
      else
        'errorKind': 'http',
    };
  }
  if (error is LxSourceException) {
    return {
      'errorKind': 'source',
      'errorCode': RegExp(r'^[a-zA-Z][a-zA-Z0-9_]{0,63}$').hasMatch(error.code)
          ? error.code
          : 'unknown',
      // 只匹配本机既有常量，转换为固定类别；不输出异常文本或 DNS 地址。
      if (error.code == 'network' &&
          error.message == VideoStrings.lxPrivateNetwork)
        'reason': 'non_public_dns',
      if (error.code == 'network' &&
          error.message == VideoStrings.lxInvalidLink)
        'reason': 'invalid_connection_uri',
    };
  }
  if (error is HandshakeException) return {'errorKind': 'tlsHandshake'};
  if (error is TlsException) return {'errorKind': 'tls'};
  if (error is SocketException) {
    return {
      'errorKind': 'socket',
      if (error.osError?.errorCode case final int code) 'osCode': code,
    };
  }
  if (error is TimeoutException) return {'errorKind': 'timeout'};
  if (error is FormatException) return {'errorKind': 'format'};
  return {'errorKind': 'unknown'};
}

void emitLxDiagnostic(
  LxDiagnosticSink? sink,
  String event,
  Map<String, Object?> fields,
) {
  if (sink == null) return;
  try {
    sink(event, fields);
  } catch (_) {
    // 诊断存储失败不得改变既有播放、错误分类或取消结果。
  }
}
