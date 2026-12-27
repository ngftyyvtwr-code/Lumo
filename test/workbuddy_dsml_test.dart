import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/skydive/dsl.dart';

void main() {
  group('ask_workbuddy DSML 兜底转换', () {
    test('带 question 参数的 DSML 转成合法 call 动作且参数无损', () {
      const raw = '<｜DSML｜invoke name="ask_workbuddy">'
          '<｜DSML｜parameter name="question">'
          'What is 2+3? Reply digits only.'
          '</｜DSML｜parameter></｜DSML｜invoke>';
      final script = tryConvertDsmlScript(raw);
      expect(script, isNotNull);
      final batch = DslParser.parse(script!);
      expect(batch.actions.length, 1);
      final a = batch.actions.first;
      expect(a.verb, 'call');
      expect(a.toolName, 'ask_workbuddy');
      final args = jsonDecode(a.toolArgs!) as Map<String, dynamic>;
      expect(args['question'], 'What is 2+3? Reply digits only.');
      expect(a.ttl, 60000);
    });

    test('裸文本参数按 question 传给 ask_workbuddy', () {
      const raw = '<｜DSML｜invoke name="ask_workbuddy">'
          '用一句话解释熵增定律</｜DSML｜invoke>';
      final script = tryConvertDsmlScript(raw);
      expect(script, isNotNull);
      final batch = DslParser.parse(script!);
      expect(batch.actions.first.toolName, 'ask_workbuddy');
      final args =
          jsonDecode(batch.actions.first.toolArgs!) as Map<String, dynamic>;
      expect(args['question'], '用一句话解释熵增定律');
    });
  });
}
