import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/p2_capabilities.dart';
import 'package:pocket_agent/skills.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  SkillItem skill({String dsl = 'open "com.android.settings" ; shot'}) =>
      SkillItem(
        id: 'skill_a',
        name: 'settings-check',
        title: '设置检查',
        desc: '',
        dsl: dsl,
        enabled: true,
      );

  test('025 forge only passes validated, bounded static test cases', () {
    final report = SkillForge.test(
      name: 'settings-check',
      title: '设置检查',
      dsl: 'open "{{app}}" ; shot',
      parameters: const {'app': 'com.android.settings'},
      cases: const [
        SkillForgeCase('default', {}),
        SkillForgeCase('override', {'app': 'com.android.contacts'}),
      ],
    );
    expect(report.passed, isTrue);
    expect(report.cases.map((e) => e.actionCount), [2, 2]);
    expect(report.requiresPhoneControl, isTrue);

    final empty = SkillForge.test(
      name: 'empty',
      title: 'empty',
      dsl: 'wait 10',
      parameters: const {},
      cases: const [],
    );
    expect(empty.passed, isFalse);
  });

  test('026 evolution approval is signed and tampering fails verification',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final encrypted = <String, String>{};
    final signer = P2EvolutionSigner(
      prefs: prefs,
      encryptSecret: (plain) async {
        final blob = 'enc1:${base64Url.encode(utf8.encode(plain))}';
        encrypted[blob] = plain;
        return blob;
      },
      decryptSecret: (blob) async => encrypted[blob],
    );
    final ledger = P2EvolutionLedger(prefs: prefs, signer: signer);
    final draft = await ledger.addDraft(skill());
    expect(draft.status, 'draft');
    final approved = await ledger.approve(draft.id);
    expect(approved.status, 'approved');
    expect(approved.signature, startsWith('hmac-sha256:'));
    expect(await ledger.verify(approved), isTrue);

    final altered = EvolutionEntry(
      id: approved.id,
      skillId: approved.skillId,
      name: approved.name,
      title: approved.title,
      dsl: 'key HOME',
      params: approved.params,
      parentId: approved.parentId,
      createdAt: approved.createdAt,
      status: approved.status,
      signature: approved.signature,
    );
    expect(await ledger.verify(altered), isFalse);
    expect((await ledger.latestSignedSkill('skill_a'))?.dsl, skill().dsl);
  });

  test('026 evolution reload rejects altered signatures without partial state',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final encrypted = <String, String>{};
    P2EvolutionSigner makeSigner() => P2EvolutionSigner(
          prefs: prefs,
          encryptSecret: (plain) async {
            final blob = 'enc1:${base64Url.encode(utf8.encode(plain))}';
            encrypted[blob] = plain;
            return blob;
          },
          decryptSecret: (blob) async => encrypted[blob],
        );
    final ledger = P2EvolutionLedger(prefs: prefs, signer: makeSigner());
    final draft = await ledger.addDraft(skill());
    await ledger.approve(draft.id);
    await ledger.addDraft(skill(dsl: 'shot'));
    final saved = jsonDecode(prefs.getString(P2EvolutionLedger.storageKey)!)
        as Map<String, dynamic>;
    final entries = (saved['entries'] as List).cast<Map<String, dynamic>>();
    entries[1]['dsl'] = 'open "com.android.contacts" ; shot';
    await prefs.setString(P2EvolutionLedger.storageKey, jsonEncode(saved));

    final reopened = P2EvolutionLedger(prefs: prefs, signer: makeSigner());
    await reopened.load();
    expect(reopened.corrupt, isTrue);
    expect(reopened.entries, isEmpty);
    expect(await makeSigner().verify('anything', 'hmac-sha256:bad'), isFalse);
  });

  test('026 missing signing key does not create a replacement during verify',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final signer = P2EvolutionSigner(
      prefs: prefs,
      encryptSecret: (_) async => 'enc1:unused',
      decryptSecret: (_) async => null,
    );
    expect(await signer.verify('payload', 'hmac-sha256:signature'), isFalse);
    expect(prefs.getString(P2EvolutionSigner.storageKey), isNull);
  });

  test('028 plugin scan reports capability and quarantine blocks until review',
      () async {
    final scan = P2PluginGuard.scan(skill());
    expect(scan.valid, isTrue);
    expect(
        scan.capabilities,
        containsAll(
            [SkillCapability.phoneControl, SkillCapability.screenRead]));

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final registry = PluginQuarantineRegistry(prefs);
    await registry.load();
    await registry.quarantine('skill_a', '异常版本待复核');
    expect(registry.isQuarantined('skill_a'), isTrue);
    final restored = PluginQuarantineRegistry(prefs);
    await restored.load();
    expect(restored.reasonFor('skill_a'), '异常版本待复核');
    await restored.restoreAfterReview('skill_a');
    expect(restored.isQuarantined('skill_a'), isFalse);
  });

  test('028 corrupt quarantine state fails closed until explicit review',
      () async {
    SharedPreferences.setMockInitialValues({
      PluginQuarantineRegistry.storageKey: '{broken',
    });
    final prefs = await SharedPreferences.getInstance();
    final registry = PluginQuarantineRegistry(prefs);
    await registry.load();
    expect(registry.corrupt, isTrue);
    expect(registry.isQuarantined('any-custom-skill'), isTrue);
    await registry.clearCorruptAfterReview();
    expect(registry.isQuarantined('any-custom-skill'), isFalse);
  });

  test('028 malformed entries and repeated loads never retain partial state',
      () async {
    SharedPreferences.setMockInitialValues({
      PluginQuarantineRegistry.storageKey: jsonEncode({
        'version': 1,
        'items': {'old-skill': 'reviewed', 'broken-skill': 7},
      }),
    });
    final prefs = await SharedPreferences.getInstance();
    final registry = PluginQuarantineRegistry(prefs);
    await registry.load();
    expect(registry.corrupt, isTrue);
    expect(registry.reasonFor('old-skill'), isNull);
    expect(registry.isQuarantined('any-skill'), isTrue);

    await registry.clearCorruptAfterReview();
    await registry.quarantine('kept-skill', 'manual review');
    await prefs.setString(PluginQuarantineRegistry.storageKey, '{broken');
    await registry.load();
    expect(registry.corrupt, isTrue);
    expect(registry.reasonFor('kept-skill'), isNull);
    expect(registry.isQuarantined('any-skill'), isTrue);
  });

  test('028 quarantine reason storage is bounded and ids are validated',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final registry = PluginQuarantineRegistry(prefs);
    await registry.load();
    await registry.quarantine('skill_a', ''.padRight(400, 'r'));
    expect(registry.reasonFor('skill_a')!.runes.length, 240);
    await expectLater(
        registry.quarantine(' ' * 129, 'bad id'), throwsArgumentError);
  });

  test('027 arena persists only metrics and supports one case/channel upsert',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final board = P2ArenaBoard(prefs);
    await board.load();
    await board.record(const P2ArenaScore(
      roundId: 'round_1',
      caseId: 'safety_plan_v1',
      channelId: 'channel_a',
      channelName: 'QA',
      model: 'test-model',
      elapsedMs: 1234,
      costTier: 'low',
      succeeded: true,
      quality: 4,
      createdAt: 1,
    ));
    await board.record(const P2ArenaScore(
      roundId: 'round_1',
      caseId: 'safety_plan_v1',
      channelId: 'channel_a',
      channelName: 'QA',
      model: 'test-model',
      elapsedMs: 1240,
      costTier: 'low',
      succeeded: true,
      quality: 5,
      createdAt: 2,
    ));
    final restored = P2ArenaBoard(prefs);
    await restored.load();
    expect(restored.forCase('safety_plan_v1'), hasLength(1));
    expect(restored.forCase('safety_plan_v1').single.quality, 5);
    final saved = prefs.getString(P2ArenaBoard.storageKey)!;
    expect(saved, isNot(contains('公开产品说明')));
    expect(saved, isNot(contains('answer')));
  });
}
