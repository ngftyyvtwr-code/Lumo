import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/counterfactual.dart';
import 'package:pocket_agent/permission_policy.dart';
import 'package:pocket_agent/skydive/safety.dart';
import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/store.dart';
import 'package:pocket_agent/pages/counterfactual_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late ChatSession session;
  setUp(() {
    session = ChatSession(id: 'qa', permissionMode: permWorkspace);
    SafetyEngine.extraBlockedPkgs = {'blocked.demo'};
  });
  tearDown(() => SafetyEngine.extraBlockedPkgs = {});
  test(
      '024 compare side-effect-free and approval risk using shared safety rules',
      () {
    final policy = const PermissionPolicy(mode: permWorkspace);
    final read = CounterfactualSimulator.evaluate('shot ; wait 1000',
        packageName: '', policy: policy);
    expect(read.valid, true);
    expect(read.steps.every((s) => s.kind == ForecastKind.safe), true);
    final delete = CounterfactualSimulator.evaluate('tap "删除文件"',
        packageName: '', policy: policy);
    expect(delete.steps.single.kind, ForecastKind.review);
    expect(delete.steps.single.safety.level, 'L2');
    final credential = CounterfactualSimulator.evaluate('type "password"',
        packageName: '', policy: policy);
    expect(credential.steps.single.safety.level, 'L3');
    final blocked = CounterfactualSimulator.evaluate('tap "继续"',
        packageName: 'blocked.demo', policy: policy);
    expect(blocked.steps.single.kind, ForecastKind.deny);
    expect(blocked.denied, 1);
    expect(blocked.ttlMs, 700);
  });
  test('024 read-only blocks writes and dynamic actions remain unknown', () {
    final ro = CounterfactualSimulator.evaluate('open "com.example.app" ; shot',
        packageName: '', policy: const PermissionPolicy(mode: permReadonly));
    expect(ro.steps.map((e) => e.kind), [ForecastKind.deny, ForecastKind.safe]);
    final skill = CounterfactualSimulator.evaluate('skill "open-app-shot"',
        packageName: '', policy: const PermissionPolicy());
    expect(skill.steps.single.kind, ForecastKind.unknown);
    expect(skill.steps.single.dynamic, true);
  });
  test('024 parser and action-budget errors are local and bounded', () {
    expect(
        CounterfactualSimulator.evaluate('tap ;',
                packageName: '', policy: const PermissionPolicy())
            .valid,
        false);
    final many = List.filled(11, 'noop').join(' ; ');
    expect(
        CounterfactualSimulator.evaluate(many,
                packageName: '', policy: const PermissionPolicy())
            .error,
        contains('E01'));
    expect(
        CounterfactualSimulator.evaluate('noop' * 5000,
                packageName: '', policy: const PermissionPolicy())
            .error,
        contains('4,000'));
  });
  testWidgets('024 simulate branches and place chosen plan into draft only',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    final store = AppStore();
    await store.load();
    String? received;
    await t.binding.setSurfaceSize(const Size(360, 820));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(MaterialApp(
        home: CounterfactualPage(
            store: store, session: session, onUseDraft: (v) => received = v)));
    await t.enterText(find.byType(TextField).at(0), 'example.demo');
    await t.enterText(find.byType(TextField).at(1), 'shot ; tap "删除文件"');
    await t.enterText(
        find.byType(TextField).at(2), 'open "com.example.app" ; shot');
    await t.tap(find.text('模拟比较'));
    await t.pumpAndSettle();
    expect(find.textContaining('按当前规则放行'), findsOneWidget);
    expect(find.textContaining('执行前需要审批'), findsOneWidget);
    expect(find.text('阻止 0'), findsWidgets);
    await t.ensureVisible(find.text('放入聊天草稿').first);
    await t.pumpAndSettle();
    await t.tap(find.text('放入聊天草稿').first);
    expect(received, 'shot ; tap "删除文件"');
  });
}
