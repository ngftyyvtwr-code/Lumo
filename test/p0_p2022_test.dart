import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/action_history.dart';
import 'package:pocket_agent/skydive/dsl.dart';
import 'package:pocket_agent/skydive/executor.dart';
import 'package:pocket_agent/skydive/snapshot.dart';
import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/pages/atlas_page.dart';
import 'package:pocket_agent/pages/chat_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pocket_agent/scene_atlas.dart';
import 'package:pocket_agent/store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(actionHistory.clear);
  testWidgets('022 open from workspace, inspect history and clear', (t) async {
    SharedPreferences.setMockInitialValues({});
    final s = AppStore();
    await s.load();
    s.onboardingDone = true;
    s.askPermissionsOnLaunch = false;
    final session = ChatSession(id: 'sample');
    s.sessions.add(session);
    await t.binding.setSurfaceSize(const Size(360, 740));
    addTearDown(() => t.binding.setSurfaceSize(null));
    actionHistory.add(ActionRecord(12, 1, 8, 'noop', 'E00'));
    await t.pumpWidget(MaterialApp(home: ChatPage(store: s, session: session)));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('打开 AI 工作区'));
    await t.pumpAndSettle();
    await t.tap(find.text('场景图谱与操作记录'));
    await t.pumpAndSettle();
    await t.tap(find.text('操作记录'));
    await t.pumpAndSettle();
    expect(find.textContaining('noop'), findsOneWidget);
    await t.tap(find.text('清空记录'));
    await t.pumpAndSettle();
    expect(find.text('还没有操作记录。'), findsOneWidget);
  });
  test('006 secure window and revoked service never reuse previous capture',
      () async {
    const channel = MethodChannel('pocket_agent/accessibility');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final replies = [
      '{"ok":true,"path":"previous","w":100,"h":200}',
      '{"ok":false,"error":"当前是安全窗口（禁止截图）"}',
      '{"ok":false,"error":"无障碍未开启"}'
    ];
    messenger.setMockMethodCallHandler(channel,
        (call) async => call.method == 'shot' ? replies.removeAt(0) : null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final e = DslExecutor();
    e.debugSetSnapshot(UiSnapshot.fromDump(
        {'package': 'qa', 'w': 100, 'h': 200, 'nodes': []}, 1));
    final batch = DslParser.parse('shot ; noop');
    expect((await e.submit(batch)).acks.first.detail['shot'], 'previous');
    for (final code in ['E04', 'E06']) {
      final ack = (await e.submit(batch)).acks.single;
      expect(ack.code, code);
      expect(ack.detail.containsKey('shot'), false);
    }
    expect(replies, isEmpty);
  });
  test('008 independent batches never share an automatically assigned id',
      () async {
    final e = DslExecutor();
    final batch = DslParser.parse('noop');
    final runs = await Future.wait(List.generate(250, (_) => e.submit(batch)));
    expect(runs.map((e) => e.id).toSet().length, 250);
  });
  test('002 readonly denies local mutations before callbacks', () async {
    int writes = 0;
    final e = DslExecutor(
        policyDecide: (v, p, ro, l, s) => ro ? 'allow' : 'deny',
        addMemory: (_) {
          writes++;
          return true;
        },
        removeMemoryByKeyword: (_) => ++writes,
        runLocalTool: (n, a) async {
          writes++;
          return '{}';
        });
    for (final action in [
      const DslAction(verb: 'remember', text: 'private'),
      const DslAction(verb: 'skill', text: 'x'),
      for (final name in [
        'memory_save',
        'memory_forget',
        'skill_save',
        'skill_run'
      ])
        DslAction(verb: 'call', toolName: name, toolArgs: 'private')
    ]) {
      final res = await e.submit(DslBatch('private', [action]));
      expect(res.acks.single.code, 'E12');
    }
    expect(writes, 0);
    final read = await e.submit(const DslBatch(
        'list', [DslAction(verb: 'call', toolName: 'skill_list')]));
    expect(read.acks.single.isOk, true);
  });
  test('008 revocation during confirmation blocks native dispatch', () async {
    var decision = 'ask';
    final e = DslExecutor(
        policyDecide: (v, p, r, l, s) => decision,
        confirm: (a, s) async {
          decision = 'deny';
          return true;
        });
    e.debugSetSnapshot(UiSnapshot.fromDump(
        {'package': 'com.example', 'w': 1080, 'h': 2400, 'nodes': []}, 1));
    final r = await e.submit(DslParser.parse('open "com.example.demo"'));
    expect(decision, 'deny');
    expect(r.acks.single.code, 'E12');
  });
  test(
      '001 003 008 010 duplicate concurrent submit, throwing observer and metadata only',
      () async {
    final deferred = Completer<bool>();
    int writes = 0;
    final e = DslExecutor(
        onProgress: (_) => throw StateError('private'),
        addMemory: (t) {
          writes++;
          return deferred.future;
        });
    final batch = DslParser.parse('remember "private" ; noop');
    final runs = List.generate(100, (_) => e.submit(batch, id: 'private'));
    await Future<void>.delayed(Duration.zero);
    expect(writes, 1);
    deferred.complete(true);
    final result = await Future.wait(runs);
    expect(
        result.every((r) => r.acks.length == 2 && r.acks.every((a) => a.isOk)),
        true);
    await e.submit(batch, id: 'private');
    expect(writes, 1);
    final log = actionHistory.records;
    expect(log.length, 2);
    expect(log.first.batch, log.last.batch);
    expect(log.first.step, 2);
    expect(log.map((e) => e.label).join(), isNot(contains('private')));
  });
  test('004 recovery after step fault and cancellation after pause', () async {
    bool stop = false;
    final e = DslExecutor(
        addMemory: (_) => throw StateError('sensitive'),
        waitIfPaused: () async {},
        shouldStop: () => stop);
    expect((await e.submit(DslParser.parse('remember "a"'))).acks.single.code,
        'E07');
    expect((await e.submit(DslParser.parse('noop'))).acks.single.isOk, true);
    stop = true;
    expect((await e.submit(DslParser.parse('noop'))).acks.single.code, 'E11');
  });
  test('005 010 bounded audit never retains untrusted names or codes', () {
    for (var i = 0; i < 10000; i++) {
      actionHistory.add(ActionRecord(i, 1, 1, 'private', 'secret'));
    }
    expect(actionHistory.records.length, 200);
    expect(actionHistory.records.last.batch, 9800);
    expect(actionHistory.records.first.label, isNot(matches('private|secret')));
    actionHistory.clear();
    expect(actionHistory.records, isEmpty);
  });
  testWidgets(
      '022 evidence, navigation, filtering, missing source and session isolation',
      (t) async {
    final s = AppStore();
    final session = ChatSession(
        id: 'here',
        messages: [ChatMessage(id: 'm', role: 'user', content: '请安排 #研究')]);
    s.sessions.add(session);
    s.createTaskPlan(
        title: '任务 #研究',
        sourceType: 'conversation',
        sourceSessionId: 'here',
        sourceMessageId: 'm');
    s.createTaskPlan(
        title: 'hidden',
        sourceType: 'conversation',
        sourceSessionId: 'other',
        sourceMessageId: 'x');
    s.createCheckpoint(session);
    final links = SceneAtlas.build(s, session).links;
    expect(links.any((e) => e.from.contains('hidden')), false);
    expect(
        links.any(
            (e) => e.relation == '可能相关' && e.evidence == Evidence.inferred),
        true);
    expect(
        links.any((e) => e.relation == '来源' && e.evidence == Evidence.explicit),
        true);
    session.messages.clear();
    expect(
        SceneAtlas.build(s, session)
            .links
            .where((e) => e.evidence == Evidence.missing)
            .length,
        2);
    await t.binding.setSurfaceSize(const Size(360, 720));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t
        .pumpWidget(MaterialApp(home: AtlasPage(store: s, session: session)));
    await t.tap(find.text('来源失效'));
    await t.pumpAndSettle();
    await t.tap(find.textContaining('原消息不可用'));
    await t.pumpAndSettle();
    expect(find.text('消息 m'), findsOneWidget);
  });
}
