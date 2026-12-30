import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/p2_capabilities.dart';
import 'package:pocket_agent/skills.dart';
import 'package:pocket_agent/skill_release.dart';
import 'package:pocket_agent/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppStore store;
  late P2EvolutionLedger ledger;
  late SharedPreferences prefs;
  final secrets = <String, String>{};
  P2EvolutionLedger makeLedger() => P2EvolutionLedger(
      prefs: prefs,
      signer: P2EvolutionSigner(
          prefs: prefs,
          encryptSecret: (value) async {
            final key = 'enc1:${secrets.length}';
            secrets[key] = value;
            return key;
          },
          decryptSecret: (key) async => secrets[key]));
  SkillItem item(String dsl, {String id = 'one'}) => SkillItem(
      id: id,
      name: id,
      title: 'local $id',
      desc: 'description',
      dsl: dsl,
      enabled: false,
      useCount: 9,
      okCount: 7,
      failCount: 2,
      createdAt: 10);
  Future<void> activate(EvolutionEntry e, {String? snapshot}) =>
      SkillRelease.applySigned(
          store: store,
          ledger: ledger,
          entry: e,
          reviewedSnapshot:
              snapshot ?? jsonEncode(store.skills.first.toJson()));
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    store = AppStore();
    await store.load();
    store.skills
      ..clear()
      ..add(item('noop'));
    ledger = makeLedger();
    await ledger.load();
  });

  test(
      '026 publishes second revision, restores selected first, keeps counters and survives reopen',
      () async {
    final v1 = await ledger.approve((await ledger.addDraft(item('noop'))).id);
    final draft =
        await ledger.addDraft(item('wait 12 ; noop'), parentId: v1.id);
    await expectLater(activate(draft), throwsStateError);
    final v2 = await ledger.approve(draft.id);
    expect(store.skills.single.dsl, 'noop');
    await activate(v2);
    expect(store.skills.single.dsl, 'wait 12 ; noop');
    await activate(v1);
    final reloaded = AppStore();
    await reloaded.load();
    final skill = reloaded.findSkill('one')!;
    expect(skill.toJson(), item('noop').toJson());
    final reopened = makeLedger();
    await reopened.load();
    expect(reopened.corrupt, isFalse);
    expect(reopened.entries.first.parentId, v1.id);
    expect(reopened.entries.length, 2);
  });

  test(
      '026 rejects stale review, cross-skill parents, quarantine, loss of signing key',
      () async {
    final signed =
        await ledger.approve((await ledger.addDraft(item('wait 10'))).id);
    final snapshot = jsonEncode(store.skills.first.toJson());
    store.skills.first.dsl = 'wait 15';
    await expectLater(activate(signed, snapshot: snapshot), throwsStateError);
    await expectLater(
        ledger.addDraft(item('noop', id: 'two'), parentId: signed.id),
        throwsStateError);
    final registry = PluginQuarantineRegistry(prefs);
    await registry.quarantine('one', 'review');
    await expectLater(activate(signed), throwsStateError);
    await registry.restoreAfterReview('one');
    await prefs.remove(P2EvolutionSigner.storageKey);
    await expectLater(activate(signed), throwsStateError);
    expect(store.skills.first.dsl, 'wait 15');
    expect(prefs.containsKey(P2EvolutionSigner.storageKey), isFalse);
  });

  test(
      '026 stale ledger cannot overwrite new records or activate after corruption',
      () async {
    final stale = makeLedger();
    await stale.load();
    final approved =
        await ledger.approve((await ledger.addDraft(item('wait 10'))).id);
    await expectLater(stale.addDraft(item('wait 11')), throwsStateError);
    final data =
        jsonDecode(prefs.getString(P2EvolutionLedger.storageKey)!) as Map;
    final records = data['entries'] as List;
    records.add(records.first);
    await prefs.setString(P2EvolutionLedger.storageKey, jsonEncode(data));
    await expectLater(activate(approved), throwsStateError);
    await ledger.load();
    expect(ledger.corrupt, isTrue);
    expect(ledger.entries, isEmpty);
  });

  test('026 oversize entries never poison the previously readable ledger',
      () async {
    await ledger.addDraft(item('noop'));
    final raw = prefs.getString(P2EvolutionLedger.storageKey);
    await expectLater(
        ledger.addDraft(item('noop')..title = 'x' * 121), throwsArgumentError);
    await expectLater(
        ledger.addDraft(item('noop')..params = {'extra': 'x' * 262144}),
        throwsStateError);
    expect(prefs.getString(P2EvolutionLedger.storageKey), raw);
    expect(ledger.entries, hasLength(1));
    await ledger.load();
    expect(ledger.corrupt, isFalse);
  });

  test(
      '025 changed generated candidate is rejected even with a previously passed report',
      () async {
    final report = SkillForge.test(
        name: 'new',
        title: 'test',
        dsl: 'noop',
        parameters: {},
        cases: const [SkillForgeCase('default', {})]);
    expect(report.passed, isTrue);
    report.candidate!.dsl = 'wait 100';
    await expectLater(
        SkillRelease.enableTested(
            store: store, report: report, reviewedSnapshot: null),
        throwsStateError);
    expect(store.findSkill('new'), isNull);
  });

  test('026 concurrent signers persist one coherent KeyStore envelope',
      () async {
    final writes = <String, String>{};
    var encryptions = 0;
    final a = P2EvolutionSigner(
        prefs: prefs,
        encryptSecret: (plain) async {
          encryptions++;
          await Future<void>.delayed(const Duration(milliseconds: 25));
          final value = 'enc1:one';
          writes[value] = plain;
          return value;
        },
        decryptSecret: (value) async => writes[value]);
    final b = P2EvolutionSigner(
        prefs: prefs,
        encryptSecret: (plain) async {
          encryptions++;
          final value = 'enc1:two';
          writes[value] = plain;
          return value;
        },
        decryptSecret: (value) async => writes[value]);
    final results = await Future.wait([a.sign('first'), b.sign('second')]);
    expect(encryptions, 1);
    expect(await a.verify('first', results.first), isTrue);
    expect(await b.verify('second', results.last), isTrue);
    final c = P2EvolutionSigner(
        prefs: prefs,
        encryptSecret: (_) async => fail('unexpected'),
        decryptSecret: (value) async => writes[value]);
    expect(await c.verify('first', results.first), isTrue);
  });
}
