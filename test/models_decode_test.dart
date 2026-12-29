import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/models.dart';

void main() {
  test('valid session data round-trips without changing fields', () {
    final original = ChatSession(
      id: 'session-1',
      title: 'Synthetic session',
      pinned: true,
      updatedAt: DateTime.utc(2026, 12, 28, 1, 2, 3),
      messages: [
        ChatMessage(
          id: 'message-1',
          role: 'assistant',
          content: 'Synthetic content',
          reasoning: 'Synthetic reasoning',
          images: ['synthetic-image-reference'],
          toolCall: ToolCallInfo(
            id: 'call-1',
            name: 'synthetic_tool',
            arguments: '{"value":"synthetic"}',
          ),
          toolCallId: 'call-1',
          toolStatus: 'allowed',
          toolResult: 'synthetic result',
          time: DateTime.utc(2026, 12, 28, 1, 2, 4),
        ),
      ],
    );

    expect(ChatSession.fromJson(original.toJson()).toJson(), original.toJson());
  });

  test('skips malformed entries and preserves recoverable session messages',
      () {
    final sessions = decodeChatSessions([
      {
        'id': 'session-1',
        'title': 'Preserved session',
        'messages': [
          {'id': 'good', 'role': 'user', 'content': 'kept'},
          42,
          {
            'id': 'recoverable',
            'role': 42,
            'content': 'also kept',
            'images': 'bad',
            'toolCall': {'id': 3, 'name': 'synthetic_tool', 'arguments': false},
            'toolCallId': false,
            'toolStatus': 7,
            'toolResult': ['bad'],
            'time': 7,
          },
        ],
      },
      42,
      <Object?, Object?>{
        1: 'ignored key',
        'id': 'session-2',
        'messages': 'bad'
      },
    ]);

    expect(sessions, hasLength(2));
    expect(sessions.first.id, 'session-1');
    expect(sessions.first.messages, hasLength(2));
    expect(sessions.first.messages.first.content, 'kept');
    expect(sessions.first.messages.last.content, 'also kept');
    expect(sessions.first.messages.last.role, 'assistant');
    expect(sessions.first.messages.last.images, isEmpty);
    expect(sessions.first.messages.last.toolCall?.id, '');
    expect(sessions.first.messages.last.toolCall?.name, 'synthetic_tool');
    expect(sessions.first.messages.last.toolCall?.arguments, '{}');
    expect(sessions.first.messages.last.toolCallId, isNull);
    expect(sessions.first.messages.last.toolStatus, isNull);
    expect(sessions.first.messages.last.toolResult, isNull);
    expect(sessions.last.id, 'session-2');
    expect(sessions.last.messages, isEmpty);
    expect(
        ChatMessage.fromJson({'id': 'synthetic', 'toolCall': 'bad'}).toolCall,
        isNull);
  });

  test('non-list session storage decodes to an empty list', () {
    expect(decodeChatSessions(null), isEmpty);
    expect(decodeChatSessions('not a list'), isEmpty);
  });
}
