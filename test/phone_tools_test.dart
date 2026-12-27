import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/tools.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('内置工具列表包含 phone_* 无障碍工具', () {
    final names =
        builtinTools.map((t) => (t['function'] as Map)['name']).toList();
    expect(
      names,
      containsAll([
        'phone_screen',
        'phone_tap',
        'phone_tap_text',
        'phone_input',
        'phone_swipe',
        'phone_global',
        'phone_open_app',
      ]),
    );
  });

  test('phone_tap 缺少坐标时返回可读错误', () async {
    final r = jsonDecode(await runTool('phone_tap', '{}')) as Map;
    expect(r['ok'], false);
    expect(r['error'], contains('坐标'));
  });

  test('phone_tap_text / phone_swipe 参数校验', () async {
    final r1 = jsonDecode(await runTool('phone_tap_text', '{}')) as Map;
    expect(r1['ok'], false);
    final r2 = jsonDecode(await runTool('phone_swipe', '{"x1":1}')) as Map;
    expect(r2['ok'], false);
    expect(r2['error'], contains('坐标'));
  });

  test('无 Android 插件环境下 phone_screen 降级为错误 JSON 而不崩溃', () async {
    final r = jsonDecode(await runTool('phone_screen', '{}')) as Map;
    expect(r['ok'], false);
    expect((r['error'] ?? '').toString(), isNotEmpty);
  });
}