import 'dart:convert';

import 'package:http/http.dart' as http;

class AstroBoxBridgeStatus {
  final List<String> devices;
  const AstroBoxBridgeStatus(this.devices);
}

class AstroBoxBridge {
  static const _base = 'http://127.0.0.1:42873';

  static Future<AstroBoxBridgeStatus> check() async {
    final response = await http
        .get(Uri.parse('$_base/health'))
        .timeout(const Duration(seconds: 3));
    if (response.statusCode != 200) {
      throw Exception('AstroBox 返回 ${response.statusCode}');
    }
    final payload = jsonDecode(response.body) as Map<String, dynamic>;
    final devices = (payload['devices'] as List<dynamic>? ?? const [])
        .map((entry) {
          if (entry is String) return entry.trim();
          if (entry is Map) return entry['name']?.toString().trim() ?? '';
          return '';
        })
        .where((name) => name.isNotEmpty)
        .toList(growable: false);
    return AstroBoxBridgeStatus(devices);
  }

  static Future<void> sendNotification(String text, {String? title}) async {
    final compact = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    final runes = compact.runes.toList(growable: false);
    final body = runes.length > 240
        ? '${String.fromCharCodes(runes.take(239))}…'
        : compact;
    final response = await http
        .post(
          Uri.parse('$_base/notify'),
          headers: const {'content-type': 'application/json'},
          body: jsonEncode({'title': title ?? 'Lumo', 'text': body}),
        )
        .timeout(const Duration(seconds: 5));
    if (response.statusCode != 200) {
      var message = 'AstroBox 返回 ${response.statusCode}';
      try {
        final payload = jsonDecode(response.body) as Map<String, dynamic>;
        message = payload['error']?.toString() ?? message;
      } catch (_) {}
      throw Exception(message);
    }
  }
}
