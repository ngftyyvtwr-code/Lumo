import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/pages/chat_page.dart';

void main() {
  test('会话 JSON 序列化可以往返', () {
    final s = ChatSession(id: 's1', title: '测试会话');
    s.messages.add(ChatMessage(id: 'm1', role: 'user', content: '你好'));
    s.messages.add(ChatMessage(
      id: 'm2',
      role: 'assistant',
      content: '你好，有什么可以帮你？',
      toolCall: ToolCallInfo(
          id: 'c1', name: 'calc', arguments: '{"expression":"1+1"}'),
      toolStatus: 'allowed',
      reasoning: '先算 1+1',
    ));

    final back = ChatSession.fromJson(s.toJson());
    expect(back.title, '测试会话');
    expect(back.messages.length, 2);
    expect(back.messages.first.content, '你好');
    expect(back.messages.last.toolCall?.name, 'calc');
    expect(back.messages.last.toolStatus, 'allowed');
    expect(back.messages.last.reasoning, '先算 1+1');
  });

  test('发起工具调用的助手消息必须回传 reasoning_content（思考模式 400 回归）', () {
    final withTool = ChatMessage(
      id: 'm3',
      role: 'assistant',
      content: '',
      reasoning: '先查一下时间',
      toolCall: ToolCallInfo(
          id: 'c2', name: 'now', arguments: '{"tz":"Asia/Shanghai"}'),
    );
    final api = buildAssistantApiMessage(withTool);
    expect(api['role'], 'assistant');
    expect(api['tool_calls'], isA<List>());
    expect(api['reasoning_content'], '先查一下时间');

    // 旧会话/思考关闭时没有思考过程：回传空串兜底而不是缺字段
    final noReasoning = ChatMessage(
      id: 'm4',
      role: 'assistant',
      content: '',
      toolCall: ToolCallInfo(id: 'c3', name: 'calc', arguments: '{}'),
    );
    expect(buildAssistantApiMessage(noReasoning)['reasoning_content'], '');

    // 普通（无工具调用）助手消息不带 reasoning_content
    final plain = ChatMessage(id: 'm5', role: 'assistant', content: '你好');
    expect(buildAssistantApiMessage(plain).containsKey('reasoning_content'),
        isFalse);
  });
}