import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/p2_capabilities.dart';
import 'package:pocket_agent/skills.dart';
import 'package:pocket_agent/skydive/executor.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SharedPreferences prefs;
  late PluginQuarantineRegistry admin;
  late SkillItem skill;
  Future<SkillRunPermit> open() =>
      SkillRunPermit.open(skill, const {}, () => skill);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    admin = PluginQuarantineRegistry(prefs);
    await admin.load();
    skill = SkillItem(
        id: 'safe',
        name: 'safe',
        title: 'Safe',
        desc: '',
        dsl: 'wait 1000 ; noop');
  });

  test('028 quarantining an active skill halts the rest of the batch',
      () async {
    final permit = await open();
    final started = Completer<void>();
    final executor = DslExecutor(
      onProgress: (_) {
        if (!started.isCompleted) started.complete();
      },
      shouldStop: () => permit.revoked,
    );
    final pending = executor.submit(permit.batch);
    await started.future;
    await admin.quarantine(skill.id, 'manual');
    await admin.restoreAfterReview(skill.id);
    final outcome = await pending;
    expect(outcome.acks.map((e) => e.code), ['E11']);
    expect(permit.revoked, isTrue);
    expect((await open()).revoked, isFalse);
  });

  test(
      '028 isolated builtins, disabled skills and changed definitions stay blocked',
      () async {
    skill.builtin = true;
    await admin.quarantine(skill.id, 'manual');
    await expectLater(open(), throwsStateError);
    await admin.restoreAfterReview(skill.id);
    final permit = await open();
    skill.enabled = false;
    expect(permit.revoked, isTrue);
    await expectLater(open(), throwsStateError);
    skill.enabled = true;
    final next = await open();
    skill.dsl = 'noop';
    expect(next.revoked, isTrue);
    final latest = await open();
    skill = SkillItem.fromJson(skill.toJson());
    expect(latest.revoked, isTrue);
  });

  test('028 another screen cannot erase revocations or cancel unrelated work',
      () async {
    final permit = await open();
    final other = PluginQuarantineRegistry(prefs);
    await other.load();
    await admin.quarantine('alpha', 'manual');
    await other.quarantine('beta', 'manual');
    expect(permit.revoked, isFalse);
    expect(admin.quarantinedIds, {'alpha', 'beta'});
    await prefs.setInt(PluginQuarantineRegistry.storageKey, 7);
    expect(permit.revoked, isTrue);
    expect(admin.corrupt, isTrue);
    await expectLater(open(), throwsStateError);
  });

  test('028 lengthy non-BMP reasons and a full registry survive reopening',
      () async {
    await admin.quarantine('emoji', '🔒' * 240);
    expect(admin.reasonFor('emoji')!.length, 240);
    final value = {
      'version': 1,
      'items': {for (int i = 0; i < 199; i++) '$i': '中' * 240}
    };
    await prefs.setString(
        PluginQuarantineRegistry.storageKey, jsonEncode(value));
    await admin.quarantine('final', 'x' * 305);
    final reloaded = PluginQuarantineRegistry(prefs);
    await reloaded.load();
    expect(reloaded.corrupt, isFalse);
    expect(reloaded.quarantinedIds, hasLength(200));
    await expectLater(admin.quarantine('overflow', 'manual'), throwsStateError);
    expect(reloaded.isQuarantined('overflow'), isTrue);
  });

  test('025 and 028 parameters cannot add actions to a reviewed template',
      () async {
    skill.dsl = 'wait {{ms}}';
    skill.params = {'ms': '10'};
    expect(
        P2PluginGuard.checkedBatch(skill, {'ms': '100'}).actions.single.waitMs,
        100);
    expect(() => P2PluginGuard.checkedBatch(skill, {'ms': '5 ; noop'}),
        throwsFormatException);
    final report = SkillForge.test(
        name: skill.name,
        title: skill.title,
        dsl: skill.dsl,
        parameters: skill.params,
        cases: const [
          SkillForgeCase('default', {}),
          SkillForgeCase('changed', {'ms': '3 ; noop'})
        ]);
    expect(report.passed, isFalse);
    await expectLater(
        SkillRunPermit.open(skill, {'ms': '1 ; noop'}, () => skill),
        throwsFormatException);
  });
}
