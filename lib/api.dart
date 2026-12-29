import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'error_display.dart';
import 'models.dart';
import 'model_nexus.dart';

export 'error_display.dart' show ApiException, describeError, shortText;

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
        m.contains('连接中断') ||
        m == '响应中断';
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

bool isNetworkUnavailableError(Object e) {
  if (e is TimeoutException ||
      e is SocketException ||
      e is HttpException ||
      e is http.ClientException) {
    return true;
  }
  final message = '$e'.toLowerCase();
  return message.contains('socketexception') ||
      message.contains('connection refused') ||
      message.contains('network is unreachable') ||
      message.contains('failed host lookup') ||
      message.contains('timed out');
}

/// 第 [attempt] 次自动重试前的等待时长（attempt 从 1 开始）：2s、4s、8s，封顶 15s。
Duration apiRetryDelay(int attempt) {
  final idx = attempt.clamp(1, 5) - 1;
  final sec = (2 << idx).clamp(2, 15);
  return Duration(seconds: sec);
}

/// 流式增量：文本片段 或 完整的工具调用列表
class ChatDelta {
  final String text;

  /// 思考过程增量（接口的 reasoning_content）
  final String reasoning;
  final List<ToolCallInfo>? toolCalls;
  final bool fromCache;
  ChatDelta({
    this.text = '',
    this.reasoning = '',
    this.toolCalls,
    this.fromCache = false,
  });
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

  static void _checkWorkstation(ModelChannel channel) {
    if (!channel.isWorkstation) return;
    if (!isSecureWorkstationBaseUrl(channel.baseUrl)) {
      throw ApiException('工作站地址无效，局域网请使用 HTTPS');
    }
    if (channel.apiKey.trim().isEmpty) throw ApiException('请提供工作站访问凭据');
  }

  static Future<List<String>> listModels(ModelChannel c,
      {http.Client? requestClient}) async {
    _checkWorkstation(c);
    final req = http.Request('GET', buildUri(c.baseUrl, '/models'))
      ..followRedirects = !c.isWorkstation
      ..headers.addAll({
        'Authorization': 'Bearer ${c.apiKey.trim()}',
        'Accept': 'application/json',
      });
    final client = requestClient ?? http.Client();
    late final http.Response resp;
    try {
      resp = await client
          .send(req)
          .then(http.Response.fromStream)
          .timeout(const Duration(seconds: 25));
    } finally {
      if (requestClient == null) client.close();
    }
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
    bool useResponseCache = false,
    http.Client? requestClient,
    bool requireDone = false,
    int? maxOutputTokens,
  }) async* {
    _checkWorkstation(channel);
    final cacheKey =
        useResponseCache && tools.isEmpty && maxOutputTokens == null
            ? modelResponseCache.requestKey(
                channel: channel,
                model: model,
                messages: messages,
                reasoningEffort: reasoningEffort,
              )
            : null;
    final cached = cacheKey == null ? null : modelResponseCache.read(cacheKey);
    if (cached != null) {
      yield ChatDelta(text: cached, fromCache: true);
      return;
    }

    final req =
        http.Request('POST', buildUri(channel.baseUrl, '/chat/completions'));
    req.followRedirects = !channel.isWorkstation;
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
      if (maxOutputTokens != null) 'max_tokens': maxOutputTokens,
      if (reasoningEffort != 'auto') 'reasoning_effort': reasoningEffort,
      if (tools.isNotEmpty) 'tools': tools,
      if (tools.isNotEmpty) 'tool_choice': 'auto',
    });

    final client = requestClient ?? http.Client();
    final acc = <int, Map<String, String>>{};
    final responseText = StringBuffer();
    var hasToolCalls = false;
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
      final body = channel.isWorkstation
          ? resp.stream.timeout(Duration(seconds: firstByteSec))
          : resp.stream;
      await for (final piece in body.transform(utf8.decoder)) {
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
          final delta = Map<String, dynamic>.from((ch['delta'] ??
              ch['message'] ??
              const <String, dynamic>{}) as Map);
          final content = delta['content'];
          if (content is String && content.isNotEmpty) {
            responseText.write(content);
            yield ChatDelta(text: content);
          }
          final reasoning = delta['reasoning_content'];
          if (reasoning is String && reasoning.isNotEmpty) {
            yield ChatDelta(reasoning: reasoning);
          }
          final tcs = delta['tool_calls'];
          if (tcs is List) {
            hasToolCalls = true;
            for (final t in tcs) {
              final m = Map<String, dynamic>.from(t as Map);
              final i = (m['index'] as num?)?.toInt() ?? 0;
              final cur = acc.putIfAbsent(
                  i,
                  () =>
                      <String, String>{'id': '', 'name': '', 'arguments': ''});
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
      if ((requireDone || channel.isWorkstation) && !done)
        throw ApiException('响应中断');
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
      if (calls.isNotEmpty) {
        yield ChatDelta(toolCalls: calls);
      } else if (done &&
          cacheKey != null &&
          !hasToolCalls &&
          responseText.isNotEmpty) {
        modelResponseCache.write(cacheKey, responseText.toString());
      }
    } finally {
      if (requestClient == null) client.close();
    }
  }
}
