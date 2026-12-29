import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final status in ['pending', 'executing', 'allowed']) {
    test('004 recover $status without replay or duplicate receipts', () async {
      SharedPreferences.setMockInitialValues({});
      final s = AppStore();
      await s.load();
      final session = s.createSession();
      session.messages.add(ChatMessage(
          id: 'assistant',
          role: 'assistant',
          toolCall: ToolCallInfo(id: 'c1', name: 'phone_tap', arguments: '{}'),
          toolStatus: status));
      await s.save(requireWrite: true);
      for (var i = 0; i < 2; i++) {
        final loaded = AppStore();
        await loaded.load();
        final items = loaded.sessionById(session.id)!.messages;
        expect(items, hasLength(2));
        expect(items.first.toolStatus, 'interrupted');
        expect(items.last.role, 'tool');
        expect(items.last.toolCallId, 'c1');
        expect(items.last.content, contains('不要自动重复'));
        await loaded.save(requireWrite: true);
      }
    });
  }
  test('004 completed tool history is unchanged on restart', () async {
    SharedPreferences.setMockInitialValues({});
    final s = AppStore();
    await s.load();
    final session = s.createSession();
    session.messages.addAll([
      ChatMessage(
          id: 'a',
          role: 'assistant',
          toolCall: ToolCallInfo(id: 'c', name: 'phone_tap', arguments: '{}'),
          toolStatus: 'allowed',
          toolResult: 'ok'),
      ChatMessage(id: 'r', role: 'tool', toolCallId: 'c', content: 'ok'),
    ]);
    await s.save(requireWrite: true);
    final loaded = AppStore();
    await loaded.load();
    expect(loaded.sessionById(session.id)!.messages.map((m) => m.toJson()),
        session.messages.map((m) => m.toJson()));
  });
  test('004 execution checkpoint requires initialized storage', () async {
    await expectLater(AppStore().save(requireWrite: true), throwsStateError);
  });
}
