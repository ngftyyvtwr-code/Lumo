import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

class ApiException implements Exception {
  final String message;

  /// 原始 HTTP 状态码与响应体（仅供调试，不直接展示给用户）
  final int? statusCode;
  final String? rawBody;

  ApiException(this.message, {this.statusCode, this.rawBody});

  /// 把接口返回的 HTTP 错误包装成可读的中文提示，
  /// 避免把整段 JSON 原样塞进消息气泡。
  factory ApiException.fromHttp(int status, String body) {
    String? serverMsg;
    try {
      final j = jsonDecode(body);
      if (j is Map) {
        final e = j['error'];
        if (e is Map && e['message'] is String) {
          serverMsg = e['message'] as String;
        } else if (j['message'] is String) {
          serverMsg = j['message'] as String;
        }
      }
    } catch (_) {
      // 非 JSON 响应体，忽略
    }
    serverMsg = serverMsg?.trim();

    String friendly;
    switch (status) {
      case 400:
      case 422:
        friendly = '请求参数有误（HTTP $status）';
        break;
      case 401:
        friendly = 'API Key 无效或已过期，请核对当前渠道的 Key 是否为最新（设置页可看各渠道 Key 尾号）（HTTP 401）';
        break;
      case 403:
        friendly = '没有权限访问该模型或接口（HTTP 403）';
        break;
      case 404:
        friendly = '接口不存在（HTTP 404），请检查 Base URL 是否填到 /v1 为止';
        break;
      case 429:
        friendly = '请求太频繁或额度不足（HTTP 429），请稍后再试';
        break;
      default:
        friendly = status >= 500
            ? '服务端暂时不可用（HTTP $status），请稍后再试'
            : '请求失败（HTTP $status）';
    }
    if ((status == 400 || status == 422) &&
        serverMsg != null &&
        serverMsg.isNotEmpty) {
      friendly = '$friendly：${shortText(serverMsg, 80)}';
    }
    return ApiException(friendly, statusCode: status, rawBody: body);
  }

  @override
  String toString() => message;
}

/// 把任意异常转成一句给用户看的短提示。
String describeError(Object e) {
  if (e is ApiException) return e.message;
  if (e is TimeoutException) return '请求响应超时，请稍后重试；若思考强度为自动/深度，可改为「关闭」后再试';
  if (e is SocketException) return '网络连接失败：无法连接到服务器，请检查 Base URL 及网络/代理（VPN/分流）设置';
  if (e is http.ClientException) {
    final m = e.message.toLowerCase();
    if (m.contains('timed out') || m.contains('timeout')) {
      return '网络连接超时：数据包发出后未收到回应，请检查网络/代理（VPN/分流）是否放行该接口';
    }
    return '网络连接异常：${shortText(e.message, 80)}（请检查 Base URL 与网络/代理设置）';
  }
  if (e is HttpException) return '网络连接异常：${shortText(e.message, 60)}';
  final s = '$e'.replaceFirst(RegExp(r'^\w*(Exception|Error):\s*'), '');
  return shortText(s, 120);
}

String shortText(String s, [int max = 160]) {
  final t = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (t.length <= max) return t;
  var end = max;
  if (end > 0) {
    final previous = t.codeUnitAt(end - 1);
    final next = t.codeUnitAt(end);
    if (previous >= 0xD800 && previous <= 0xDBFF &&
        next >= 0xDC00 && next <= 0xDFFF) {
      end--;
    }
  }
  return '${t.substring(0, end)}…';
}
