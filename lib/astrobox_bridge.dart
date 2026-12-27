import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

class AstroBoxBridgeStatus {
  final List<String> devices;
  final bool interconnect;
  final bool watchActive;
  final bool supportsExchange;
  /// 插件报告的快应用互联注册失败原因（1.3.2+ 才有，例如 permission denied）
  final String registerError;
  const AstroBoxBridgeStatus(this.devices, {
    this.interconnect = false,
    this.watchActive = false,
    this.supportsExchange = false,
    this.registerError = '',
  });

  factory AstroBoxBridgeStatus.parse(Map<String, dynamic> payload) {
    final values = payload['devices'];
    if (payload['ok'] != true || values is! List) {
      throw const BridgeIssue('插件返回的连接状态无效');
    }
    final devices = values.map((entry) {
      if (entry is String) return entry.trim();
      if (entry is Map) return entry['name']?.toString().trim() ?? '';
      return '';
    }).where((name) => name.isNotEmpty).toSet().toList(growable: false);
    final ready = devices.isNotEmpty && payload['interconnect'] == true;
    return AstroBoxBridgeStatus(devices,
      interconnect: ready,
      watchActive: ready && payload['watch_active'] == true,
      supportsExchange: payload['exchange'] == true,
      registerError: (payload['register_error'] ?? '').toString().trim());
  }

  int get deviceCount => devices.length;
  String get name => devices.join('、');
  bool get _denied => registerError.toLowerCase().contains('permission');

  String get label {
    if (devices.isEmpty) {
      return _denied
          ? '插件已响应，手环未连接（上次互联注册被拒：$registerError）'
          : '插件已响应，手环未连接。请在 AstroBox 点「重新连接」。若找不到设备，请将手环靠近手机并在手环上打开「连接新手机」模式。';
    }
    final name = devices.join('、');
    if (!interconnect) {
      if (_denied) {
        return '$name 已连接，但互联权限被拒（$registerError）：到 AstroBox → 插件 → Lumo 手环联动 → 权限设置，把「设备互联通信」改成「允许」，再重连手环';
      }
      if (registerError.isNotEmpty) {
        return '$name 已连接，互联注册失败（$registerError）。请检查 AstroBox 插件状态后刷新。';
      }
      return '$name 已连接，快应用互联尚未就绪（请在 AstroBox 更新并启用「Lumo 手环联动」插件 1.3.2+，手环上打开 Lumo 快应用；仍不行就在 AstroBox 里重连一次手环）';
    }
    if (watchActive) return '$name 已连接，刚收到手环快应用消息';
    return '$name 已连接，互联已注册，等待手环回应';
  }
}

class BridgeIssue implements Exception {
  final String message;
  const BridgeIssue(this.message);
  @override String toString() => message;
}

class AstroBoxBridge {
  static const _base = 'http://127.0.0.1:42873';
  static String lastDelivery = '';

  static Map<String, dynamic> parseReply(http.Response response) {
    if (response.statusCode == 409) throw const BridgeIssue('手环未连接，请先在 AstroBox 中重连');
    if ([401,403].contains(response.statusCode)) throw const BridgeIssue('请在 AstroBox 中允许穿戴设备通知');
    if (response.statusCode == 502) throw const BridgeIssue('AstroBox 未能发送，请检查蓝牙和手环连接');
    if (response.statusCode != 200) throw BridgeIssue('插件请求失败（${response.statusCode}）');
    try {
      final data = jsonDecode(utf8.decode(response.bodyBytes));
      if (data is Map<String,dynamic> && data['ok'] == true) return data;
    } catch (_) {}
    throw const BridgeIssue('未收到插件的成功回执');
  }

  static Future<Map<String, dynamic>> _request(String path, [Map<String,dynamic>? data]) async {
    final client = http.Client();
    try {
      final url = Uri.parse('$_base$path');
      final response = data == null
          ? await client.get(url).timeout(const Duration(seconds: 4))
          : await client.post(url,
              headers: const {'content-type':'application/json; charset=utf-8'},
              body: utf8.encode(jsonEncode(data))).timeout(const Duration(seconds: 6));
      return parseReply(response);
    } on TimeoutException {
      throw const BridgeIssue('AstroBox 响应超时，请检查插件和权限提示');
    } on http.ClientException {
      throw const BridgeIssue('插件未响应，请先打开 AstroBox 并确认已启用「Lumo 手环联动」');
    } finally { client.close(); }
  }

  static Future<AstroBoxBridgeStatus> check() async =>
      AstroBoxBridgeStatus.parse(await _request('/health'));

  static String compactText(String text) {
    final compact = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    final runes = compact.runes.take(241).toList(growable: false);
    return runes.length > 240 ? '${String.fromCharCodes(runes.take(239))}…' : compact;
  }

  static Future<void> sendNotification(String text, {String? title}) async {
    try {
      final message = compactText(text);
      if(message.isEmpty) throw const BridgeIssue('没有可发送的内容');
      await _request('/notify', {'title':title ?? 'Lumo','text':message});
      lastDelivery = '上次通知已交给 AstroBox';
    } catch (e) {
      lastDelivery = '上次通知未确认 · $e';
      rethrow;
    }
  }
}
