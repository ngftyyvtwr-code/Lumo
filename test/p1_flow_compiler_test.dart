import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/flow_compiler.dart';
import 'package:pocket_agent/p2_capabilities.dart';
import 'package:pocket_agent/skydive/dsl.dart';
import 'package:pocket_agent/skydive/executor.dart';
import 'package:pocket_agent/skydive/snapshot.dart';
import 'package:pocket_agent/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('013 controlled Chinese flow compiles, persists, reviews and reopens',
      () async {
    final steps = FlowCompiler.compile('先打开系统设置，然后等待 0.5 秒，最后返回。');
    expect(steps.map((s) => s.kind),
        [VisualFlowKind.openApp, VisualFlowKind.wait, VisualFlowKind.key]);
    final dsl = steps.map((s) => s.toDsl()).join(' ; ');
    expect(dsl, 'open "com.android.settings" ttl=8000 ; wait 500 ; key BACK');
    SharedPreferences.setMockInitialValues({});
    final s = AppStore();
    await s.load();
    expect(s.saveSkill(name: 'settings-flow', dsl: dsl).ok, isTrue);
    await s.save(requireWrite: true);
    final reopened = AppStore();
    await reopened.load();
    final sk = reopened.findSkill('settings-flow')!;
    final permit =
        await SkillRunPermit.open(sk, {}, () => reopened.findSkill(sk.id));
    expect(permit.batch.actions.first.text, 'com.android.settings');
    expect(permit.batch.actions.last.keyName, 'BACK');
    expect(permit.revoked, isFalse);
  });

  test(
      '013 quoted text remains one step and unsupported clauses do not partially compile',
      () {
    final list = FlowCompiler.compile('输入“甲，乙；丙”，点击「确认」，截图');
    expect(list, hasLength(3));
    expect(list.first.value, '甲，乙；丙');
    for (final input in [
      '打开设置，然后自行处理',
      '输入“未闭合',
      '等待 5.1 秒',
      '等待 0 秒',
      '打开设置并点击支付',
      '输入未加引号',
      '打开设置 ; key HOME',
      '截图，' * 11
    ]) {
      expect(() => FlowCompiler.compile(input), throwsFormatException,
          reason: input);
    }
  });

  test(
      '008 L3 still requires individual confirmation despite an allow callback',
      () async {
    var asked = 0;
    final exec = DslExecutor(
        autoApproveAll: true,
        policyDecide: (_, __, ___, ____, _____) => 'allow',
        confirm: (action, safety) async {
          asked++;
          expect(safety.level, 'L3');
          return false;
        })
      ..debugSetSnapshot(UiSnapshot.fromDump(
          {'package': 'com.example.demo', 'w': 1080, 'h': 2400, 'nodes': []},
          1));
    final outcome = await exec.submit(DslParser.parse('type "安全设置" ; noop'));
    expect(asked, 1);
    expect(outcome.acks.single.code, 'E11');
  });
}
