import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'models.dart';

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
        if (e is Map && e['message'] != null) {
          serverMsg = e['message'].toString();
        } else if (j['message'] != null) {
          serverMsg = j['message'].toString();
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

/// 判断模型请求异常是否适合自动重试：
/// 超时、网络断连、限流 429、服务端 408/5xx 自动重试；401/403 鉴权失败、400/404 参数或地址错误不重试。
bool isRetryableApiError(Object e) {
  if (e is ApiException) {
    final code = e.statusCode;
    if (code == 401 || code == 403) return false;
    if (code != null) {
      return code == 408 ||
          code == 409 ||
          code == 429 ||
          code == 500 ||
          code == 502 ||
          code == 503 ||
          code == 504 ||
          code == 529;
    }
    final m = e.message;
    return m.contains('超时') ||
        m.toLowerCase().contains('timed out') ||
        m.toLowerCase().contains('timeout') ||
        m.contains('连接被重置') ||
        m.contains('连接中断');
  }
  if (e is TimeoutException ||
      e is SocketException ||
      e is HttpException ||
      e is http.ClientException) {
    return true;
  }
  final s = '$e'.toLowerCase();
  return s.contains('socketexception') ||
      s.contains('connection reset') ||
      s.contains('connection closed') ||
      s.contains('timeoutexception');
}

/// 第 [attempt] 次自动重试前的等待时长（attempt 从 1 开始）：2s、4s、8s，封顶 15s。
Duration apiRetryDelay(int attempt) {
  final idx = attempt.clamp(1, 5) - 1;
  final sec = (2 << idx).clamp(2, 15);
  return Duration(seconds: sec);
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

/// 流式增量：文本片段 或 完整的工具调用列表
class ChatDelta {
  final String text;

  /// 思考过程增量（接口的 reasoning_content）
  final String reasoning;
  final List<ToolCallInfo>? toolCalls;
  ChatDelta({this.text = '', this.reasoning = '', this.toolCalls});
}

String shortText(String s, [int max = 160]) {
  final t = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  return t.length > max ? '${t.substring(0, max)}…' : t;
}

class ApiClient {
  /// 允许用户填 https://api.x.com/v1 或 https://api.x.com/v1/
  static Uri buildUri(String baseUrl, String path) {
    var b = baseUrl.trim();
    while (b.endsWith('/')) {
      b = b.substring(0, b.length - 1);
    }
    if (b.endsWith('/chat/completions')) {
      b = b.substring(0, b.length - '/chat/completions'.length);
    }
    if (!b.startsWith('http://') && !b.startsWith('https://')) {
      b = 'https://$b';
    }
    return Uri.parse('$b$path');
  }

  static Future<List<String>> listModels(ModelChannel c) async {
    final uri = buildUri(c.baseUrl, '/models');
    final resp = await http.get(uri, headers: {
      'Authorization': 'Bearer ${c.apiKey.trim()}',
      'Accept': 'application/json',
    }).timeout(const Duration(seconds: 25));
    if (resp.statusCode != 200) {
      throw ApiException.fromHttp(resp.statusCode, resp.body);
    }
    final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
    final data = decoded is Map
        ? (decoded['data'] ?? decoded['models'] ?? const []) as List
        : (decoded as List);
    final ids = <String>[];
    for (final e in data) {
      if (e is Map) {
        final id = e['id'] ?? e['name'];
        if (id != null) ids.add(id.toString());
      } else if (e is String) {
        ids.add(e);
      }
    }
    if (ids.isEmpty) throw ApiException('该渠道没有返回可用模型');
    ids.sort();
    return ids;
  }

  /// 流式对话（OpenAI 兼容 /chat/completions，SSE）
  /// [reasoningEffort] 为思考强度：auto（不传，跟随模型默认）| none | low | medium | high
  static Stream<ChatDelta> chatStream({
    required ModelChannel channel,
    required String model,
    required List<Map<String, dynamic>> messages,
    List<Map<String, dynamic>> tools = const [],
    String reasoningEffort = 'auto',
  }) async* {
    final req = http.Request('POST', buildUri(channel.baseUrl, '/chat/completions'));
    req.headers.addAll({
      'Content-Type': 'application/json',
      'Authorization': 'Bearer ${channel.apiKey.trim()}',
      'Accept': 'text/event-stream',
    });
    req.body = jsonEncode({
      'model': model,
      'messages': messages,
      'stream': true,
      'temperature': 0.7,
      if (reasoningEffort != 'auto') 'reasoning_effort': reasoningEffort,
      if (tools.isNotEmpty) 'tools': tools,
      if (tools.isNotEmpty) 'tool_choice': 'auto',
    });

    final client = http.Client();
    final acc = <int, Map<String, String>>{};
    var done = false;
    final firstByteSec = reasoningEffort == 'none' ? 60 : 120;
    try {
      final resp = await client
          .send(req)
          .timeout(Duration(seconds: firstByteSec), onTimeout: () {
        throw ApiException(
            '模型响应超时（${firstByteSec}s 未返回首个数据包）：模型可能还在长思考。建议把输入框下方的「思考强度」调为「关闭」后重试；若思考已关闭仍超时，再检查网络/代理或 Base URL');
      });
      if (resp.statusCode != 200) {
        final body = await resp.stream.bytesToString();
        throw ApiException.fromHttp(resp.statusCode, body);
      }
      var buffer = '';
      await for (final piece in resp.stream.transform(utf8.decoder)) {
        buffer += piece;
        var idx = buffer.indexOf('\n');
        while (idx >= 0) {
          final line = buffer.substring(0, idx).trim();
          buffer = buffer.substring(idx + 1);
          idx = buffer.indexOf('\n');
          if (!line.startsWith('data:')) continue;
          final payload = line.substring(5).trim();
          if (payload.isEmpty) continue;
          if (payload == '[DONE]') {
            done = true;
            break;
          }
          Map<String, dynamic> j;
          try {
            j = jsonDecode(payload) as Map<String, dynamic>;
          } catch (_) {
            continue;
          }
          final choices = (j['choices'] ?? const []) as List;
          if (choices.isEmpty) continue;
          final ch = Map<String, dynamic>.from(choices.first as Map);
          final delta = Map<String, dynamic>.from(
              (ch['delta'] ?? ch['message'] ?? const <String, dynamic>{}) as Map);
          final content = delta['content'];
          if (content is String && content.isNotEmpty) {
            yield ChatDelta(text: content);
          }
          final reasoning = delta['reasoning_content'];
          if (reasoning is String && reasoning.isNotEmpty) {
            yield ChatDelta(reasoning: reasoning);
          }
          final tcs = delta['tool_calls'];
          if (tcs is List) {
            for (final t in tcs) {
              final m = Map<String, dynamic>.from(t as Map);
              final i = (m['index'] as num?)?.toInt() ?? 0;
              final cur = acc.putIfAbsent(
                  i, () => <String, String>{'id': '', 'name': '', 'arguments': ''});
              if (m['id'] != null) cur['id'] = m['id'].toString();
              final fn = m['function'];
              if (fn is Map) {
                if (fn['name'] != null) cur['name'] = fn['name'].toString();
                if (fn['arguments'] != null) {
                  cur['arguments'] = '${cur['arguments']}${fn['arguments']}';
                }
              }
            }
          }
        }
        if (done) break;
      }
      final calls = <ToolCallInfo>[];
      acc.forEach((i, v) {
        if ((v['name'] ?? '').isNotEmpty) {
          calls.add(ToolCallInfo(
            id: (v['id'] ?? '').isEmpty ? 'call_$i' : v['id']!,
            name: v['name']!,
            arguments: (v['arguments'] ?? '').isEmpty ? '{}' : v['arguments']!,
          ));
        }
      });
      if (calls.isNotEmpty) yield ChatDelta(toolCalls: calls);
    } finally {
      client.close();
    }
  }
}