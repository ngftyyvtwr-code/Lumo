import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/pages/horizon_page.dart';
import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
      '020 reloaded plan navigates to its exact source and handles deletion',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    final first = AppStore();
    await first.load();
    final source = ChatSession(id: 'original', messages: [
      ChatMessage(id: 'm', role: 'user', content: 'original text')
    ]);
    first.sessions.add(source);
    final plan = first.createTaskPlan(
        title: 'tracked',
        sourceType: 'conversation',
        sourceSessionId: source.id,
        sourceMessageId: 'm')!;
    first.updateTaskPlanStatus(plan.id, 'active');
    await first.save();
    final store = AppStore();
    await store.load();
    ChatSession? opened;
    await t.pumpWidget(MaterialApp(
        home: HorizonPage(
            store: store,
            currentSession: ChatSession(id: 'other'),
            onOpenSession: (s) => opened = s)));
    Future<void> tap(Finder f) async {
      await t.tap(f);
      await t.pumpAndSettle();
    }

    Future<void> inspect() async {
      await tap(find.byTooltip('计划操作'));
      await tap(find.text('查看来源'));
    }

    await inspect();
    expect(find.text('original text'), findsOneWidget);
    await tap(find.text('打开来源会话'));
    expect(opened?.id, 'original');
    store.sessions.removeWhere((s) => s.id == 'original');
    await inspect();
    expect(find.textContaining('来源消息不可用'), findsOneWidget);
    expect(find.text('打开来源会话'), findsNothing);
    expect(find.text('original text'), findsNothing);
  });
}
