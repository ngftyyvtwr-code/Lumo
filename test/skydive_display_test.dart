import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/skydive/dsl.dart';

void main() {
  group('Skydive 聊天展示层格式化', () {
    test('done 引号文本解包为干净答案，非 done 返回 null', () {
      expect(skydiveDoneAnswerText('done "WorkBuddy 的回答：巴黎"'), 'WorkBuddy 的回答：巴黎');
      expect(skydiveDoneAnswerText('  done "第一行\\n第二行 \\"引用\\""  '), '第一行\n第二行 "引用"');
      expect(skydiveDoneAnswerText('done 已完成'), '已完成');
      expect(skydiveDoneAnswerText('done ""'), '已完成');
      expect(skydiveDoneAnswerText('call ask_workbuddy "{}"'), isNull);
      expect(skydiveDoneAnswerText('tap (100,200)'), isNull);
    });

    test('回执 JSON 摘要提取工具名、状态码与耗时', () {
      const r = '〔Skydive 回执〕{"id":"r1_0","done":false,"acks":[{"id":"r1_0",'
          '"phase":"executed","result":"ok","code":"E00","ms":20336,'
          '"detail":{"tool":"ask_workbuddy","result":"{\\"ok\\":true}"}}]}';
      final s = skydiveReceiptSummary(r);
      expect(s, contains('ask_workbuddy'));
      expect(s, contains('E00'));
      expect(s, contains('20.3s'));
      expect(s.startsWith('ask_workbuddy'), isTrue);
    });

    test('done 回执与错误回执摘要正确识别', () {
      const d = '〔Skydive 回执〕{"done":true,"message":"巴黎","acks":[]}';
      expect(skydiveReceiptSummary(d), contains('任务已完成'));
      expect(skydiveReceiptSummary(d), contains('巴黎'));

      const e = '〔Skydive 回执〕E01 解析失败：未知动词';
      expect(skydiveReceiptSummary(e), contains('E01 解析失败'));
    });
  });
}
