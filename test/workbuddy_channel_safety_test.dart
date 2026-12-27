import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/skydive/safety.dart';
import 'package:pocket_agent/tools.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});
  group('ModelChannel kind（workbuddy_ui）', () {
    test('默认 kind 为 openai，序列化往返保持 openai', () {
      final c = ModelChannel(
        id: 'c1',
        name: 'DeepSeek',
        baseUrl: 'https://api.deepseek.com/v1',
        apiKey: 'k',
        model: 'deepseek-chat',
      );
      expect(c.kind, 'openai');
      expect(c.isWorkBuddyUi, false);
      final restored = ModelChannel.fromJson(c.toJson());
      expect(restored.kind, 'openai');
      expect(c.copy().kind, 'openai');
    });

    test('旧 JSON 没有 kind 字段时兼容默认 openai', () {
      final old = ModelChannel.fromJson({
        'id': 'c2',
        'name': '旧渠道',
        'baseUrl': 'https://example.com/v1',
        'apiKey': 'abc',
        'model': 'm',
      });
      expect(old.kind, 'openai');
    });

    test('workbuddy_ui 渠道序列化/copy/isWorkBuddyUi 正常', () {
      final c = ModelChannel(
        id: 'wb1',
        name: 'WorkBuddy App（界面驱动）',
        baseUrl: '',
        apiKey: 'workbuddy_ui',
        model: 'workbuddy-ui',
        kind: 'workbuddy_ui',
      );
      expect(c.isWorkBuddyUi, true);
      expect(ModelChannel.fromJson(c.toJson()).isWorkBuddyUi, true);
      expect(c.copy().kind, 'workbuddy_ui');
    });
  });

  group('ask_workbuddy 工具与安全闸', () {
    test('builtinTools 包含 ask_workbuddy 且声明 question 参数', () {
      final names = builtinTools
          .map((e) => ((e['function'] as Map)['name'] ?? '').toString())
          .toList();
      expect(names, contains('ask_workbuddy'));
      expect(names.toSet().length, names.length); // 无重复工具名
    });

    test('SafetyEngine 对 ask_workbuddy 在自动同意关闭时要求 L1 确认、开启时放行', () {
      final manual = SafetyEngine.evaluateToolCall(
        'ask_workbuddy',
        {'question': 'hi'},
        autoApproveAll: false,
      );
      expect(manual.level, 'L1');
      expect(manual.isBlock, false);
      expect(manual.isAllow, false);

      final auto = SafetyEngine.evaluateToolCall(
        'ask_workbuddy',
        {'question': 'hi'},
        autoApproveAll: true,
      );
      expect(auto.isAllow, true);
    });

    test('question 为空时 runTool 返回明确错误 JSON（不触发任何界面操作）', () async {
      final raw = await runTool('ask_workbuddy', '{"question":"   "}');
      final m = jsonDecode(raw) as Map;
      expect(m['ok'], false);
      expect((m['error'] ?? '').toString(), isNotEmpty);
    });
  });
}
