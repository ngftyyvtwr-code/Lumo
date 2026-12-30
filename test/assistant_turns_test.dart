import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_agent/assistant_turns.dart';
import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/pages/chat_page.dart';
import 'package:pocket_agent/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

ChatMessage msg(String role, String text) =>
    ChatMessage(id: newId(), role: role, content: text);

ChatMessage call([String status = 'allowed']) => ChatMessage(
    id: newId(),
    role: 'assistant',
    toolStatus: status,
    toolCall: ToolCallInfo(id: 'c1', name: 'demo', arguments: '{}'));

ChatMessage result(String text) =>
    ChatMessage(id: newId(), role: 'tool', content: text, toolCallId: 'c1');

const receipt = '〔Skydive 回执〕{"acks":[{"code":"E00","ms":35}]}';

void main() {
  test('tool and DSL history expand in the exact original order', () {
    final messages = [
      msg('user', '问题'),
      call(),
      result('ok'),
      msg('assistant', 'shot'),
      msg('user', receipt),
      msg('assistant', 'done "答复"'),
    ];
    final original = jsonEncode(messages);
    final rows = chatDisplayRows(messages, {});
    expect(rows.map((r) => r.count), [0, 4, 0]);
    expect(rows[1].actions, 2);
    final expanded = chatDisplayRows(messages, {messages[1]});
    expect(expanded.where((r) => !r.isHistory).map((r) => r.first), messages);
    expect(jsonEncode(messages), original);
  });

  test('real user corrections separate turns and preserve the final answer',
      () {
    final messages = [
      msg('user', '甲'),
      msg('assistant', '准备'),
      msg('assistant', '结果'),
      msg('user', '〔用户插话〕补充'),
      msg('assistant', '乙'),
      msg('user', '〔用户中途插话·图片〕'),
      msg('assistant', '丙'),
    ];
    final rows = chatDisplayRows(messages, {});
    expect(rows.where((row) => row.isHistory).single.first, messages[1]);
    expect(rows.map((row) => row.first), messages);
  });

  test('quoting a receipt is a new prompt even after saving and reopening', () {
    final quote = ChatMessage(
        id: 'quoted', role: 'user', userAuthored: true, content: receipt);
    final restored = ChatMessage.fromJson(quote.toJson());
    final items = [
      msg('assistant', '第一条回复'),
      restored,
      msg('assistant', '第二条回复')
    ];
    expect(chatDisplayRows(items, {}).every((r) => !r.isHistory), isTrue);
    expect(isAssistantReceipt(restored), isFalse);
    expect(isAssistantReceipt(msg('user', receipt)), isTrue);
  });

  test('live updates invalidate a long receipt and a changed tool status', () {
    final large = 'x' * 8000;
    final items = [call(), result(large), msg('assistant', '完成')];
    expect(chatDisplayRows(items, {}).first.isHistory, isTrue);
    items[1].content = '$large{"ok":false}';
    expect(chatDisplayRows(items, {}).every((r) => !r.isHistory), isTrue);
    items[1].content = large;
    items.first.toolStatus = 'interrupted';
    expect(chatDisplayRows(items, {}).every((r) => !r.isHistory), isTrue);
    items.first.toolStatus = 'allowed';
    expect(chatDisplayRows(items, {}).first.isHistory, isTrue);
  });

  test('unresolved calls, denial, errors and streaming stay in sight', () {
    for (final status in ['pending', 'executing', 'denied', 'interrupted']) {
      expect(
          chatDisplayRows([call(status), result('ok')], {})
              .every((r) => !r.isHistory),
          isTrue);
    }
    expect(chatDisplayRows([call()], {}).single.isHistory, isFalse);
    for (final error in ['{"ok":false}', '工具执行异常', '{"error":"failed"}']) {
      expect(
          chatDisplayRows([call(), result(error)], {})
              .every((r) => !r.isHistory),
          isTrue);
    }
    final items = [
      msg('assistant', '保留答复'),
      msg('assistant', '⚠️ 请求失败'),
      msg('user', receipt.replaceFirst('E00', 'E11')),
      msg('assistant', '生成中')..streaming = true,
    ];
    expect(chatDisplayRows(items, {}).every((r) => !r.isHistory), isTrue);
  });

  testWidgets(
      'collapsed history can reopen on narrow screens without altering the checkpoint',
      (t) async {
    await t.binding.setSurfaceSize(const Size(360, 860));
    addTearDown(() => t.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    final store = AppStore();
    await store.load();
    store.onboardingDone = true;
    store.askPermissionsOnLaunch = false;
    final session = store.createSession();
    session.messages.addAll([
      msg('user', '整理任务'),
      call(),
      result('工具已返回'),
      msg('assistant', 'done "整理完毕"'),
    ]);
    final checkpoint = store.createCheckpoint(session)!;
    await t.pumpWidget(
        MaterialApp(home: ChatPage(store: store, session: session)));
    await t.pumpAndSettle();
    expect(find.text('整理完毕', findRichText: true), findsOneWidget);
    expect(find.text('工具已返回'), findsNothing);
    await t.tap(find.text('操作过程 · 1 次'));
    await t.pumpAndSettle();
    expect(find.text('工具已返回'), findsOneWidget);
    await t.tap(find.text('收起'));
    await t.pumpAndSettle();
    expect(find.text('工具已返回'), findsNothing);
    expect(store.checkpointAvailable(checkpoint), isTrue);
  });
}
