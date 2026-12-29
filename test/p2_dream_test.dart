import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/dream.dart';
import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/store.dart';
import 'package:pocket_agent/pages/dream_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

ModelChannel channel(String id) => ModelChannel(
    id: id,
    name: id,
    model: 'model-$id',
    apiKey: 'qa-key',
    baseUrl: 'https://example.test');

class FakeRequest extends DreamRequest {
  FakeRequest(super.selected, super.candidates);
  @override
  Future<Map<int, String>> run() async => {1: '新步骤'};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('023 bounded inputs, isolation, preference learning and capped reports',
      () async {
    SharedPreferences.setMockInitialValues({});
    final s = AppStore();
    await s.load();
    final a = s.createTaskPlan(title: 't1')!..updatedAt = 1;
    final b = s.createTaskPlan(title: 't2', nextStep: 'old')!..updatedAt = 2;
    s.createTaskPlan(
        title: 'hidden',
        sourceType: 'conversation',
        sourceSessionId: 'elsewhere');
    s.createTaskPlan(title: 'paused')!.status = 'paused';
    final j = s.dreamJournal;
    expect(j.prepare(s.taskPlans, 'here', 5).map((e) => e.id), [b.id, a.id]);
    final r = DreamReport(1, 1, 1, 1, '成功');
    j.vote(DreamCandidate(a), r, true);
    for (int i = 0; i < 25; i++) {
      j.record(DreamReport(i, 1, 1, 0, '失败'));
    }
    j.record(r);
    await s.save();
    final restored = AppStore();
    await restored.load();
    expect(restored.dreamJournal.reports.length, 20);
    expect(restored.dreamJournal.reports.first.accepted, 1);
    expect(
        restored.dreamJournal.prepare(restored.taskPlans, 'here', 1).single.id,
        a.id);
    expect(jsonEncode(j.toJson()), isNot(contains('t1')));
  });
  test('023 ignores duplicate, invalid and out of range answers', () {
    expect(
        DreamRequest.parse(
            '{"suggestions":[{"index":1,"nextStep":"yes"},{"index":1,"nextStep":"no"},{"index":2,"nextStep":"no"}]}',
            1),
        {1: 'yes'});
    expect(() => DreamRequest.parse('{"suggestions":[]}', 1),
        throwsFormatException);
  });
  for (final action in ['approve', 'reject', 'stale', 'readonly', 'changed']) {
    testWidgets('023 confirm and review $action', (t) async {
      SharedPreferences.setMockInitialValues({});
      final s = AppStore();
      await s.load();
      final session = ChatSession(id: 'here');
      final p = s.createTaskPlan(title: '演示计划')!;
      s.channels.addAll([channel('first'), channel('current')]);
      s.currentChannelId = 'current';
      int calls = 0;
      await t.binding.setSurfaceSize(const Size(360, 820));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(MaterialApp(
          home: DreamPage(
              store: s,
              session: session,
              busy: () => false,
              requestFactory: (c, p) {
                calls++;
                expect(c.model, 'model-current');
                return FakeRequest(c, p);
              })));
      Future<void> tap(String text) async {
        await t.tap(find.text(text));
        await t.pumpAndSettle();
      }

      await tap('立即准备');
      await tap('演示计划');
      await tap('预览发送内容（1）');
      expect(calls, 0);
      if (action == 'changed') s.currentChannelId = 'first';
      await tap('确认生成');
      expect(p.nextStep, isEmpty);
      if (action == 'changed') {
        expect(calls, 0);
        return;
      }
      expect(calls, 1);
      if (action == 'stale') s.updateTaskPlanNextStep(p.id, 'external');
      if (action == 'readonly') session.permissionMode = 'readonly';
      await tap(action == 'reject' ? '不采纳' : '采纳并更新下一步');
      expect(
          p.nextStep,
          action == 'approve'
              ? '新步骤'
              : action == 'stale'
                  ? 'external'
                  : '');
      expect(
          s.dreamJournal.emptyScore,
          action == 'approve'
              ? 1
              : action == 'reject'
                  ? -1
                  : 0);
    });
  }
  testWidgets('023 idle prepares once after 15 seconds and never sends',
      (t) async {
    final s = AppStore();
    s.createTaskPlan(title: '待处理');
    await t.binding.setSurfaceSize(const Size(380, 820));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(MaterialApp(
        home: DreamPage(
            store: s, session: ChatSession(id: 'qa'), busy: () => false)));
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.tap(find.byType(Switch));
    await t.pump(const Duration(seconds: 14));
    expect(find.text('待处理'), findsNothing);
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    expect(find.text('待处理'), findsOneWidget);
    expect(s.dreamJournal.reports, isEmpty);
  });
}
