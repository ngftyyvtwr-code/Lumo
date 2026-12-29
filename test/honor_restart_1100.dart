import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/store.dart';
import 'package:pocket_agent/phone_control.dart';
import 'package:pocket_agent/p2_capabilities.dart';
import 'package:pocket_agent/p2_capsule.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MaterialApp(
      home: Scaffold(body: Center(child: Text('Lumo · 本地恢复验证')))));
  SharedPreferences.setPrefix('lumo_qa_1229_1100.');
  final p = await SharedPreferences.getInstance();
  final s = AppStore();
  final cipher = AndroidPassphraseCapsuleCipher();
  const pass = 'Synthetic-only-1229';
  final signer = P2EvolutionSigner(
      prefs: p,
      encryptSecret: PhoneControl.encryptSecret,
      decryptSecret: PhoneControl.decryptSecret);
  void check(bool ok, String id) {
    debugPrint('LUMO1100 $id $ok');
  }

  try {
    await s.load();
    if (!p.containsKey('ready')) {
      final source = ChatSession(
          id: 'source',
          messages: [ChatMessage(id: 'm1', role: 'user', content: 'first')]);
      s.sessions.add(source);
      s.createCheckpoint(source)!;
      source.messages
          .add(ChatMessage(id: 'm2', role: 'user', content: 'second'));
      final a = s.createPocketApp('qa-app')!;
      s.setPocketAppData(a.id, a.components.last.id, 17);
      final plan = s.createTaskPlan(
          title: 'demo',
          sourceType: 'conversation',
          sourceSessionId: 'source',
          sourceMessageId: 'm1')!;
      s.updateTaskPlanStatus(plan.id, 'active');
      check(await s.addMemory('qa-memory', layer: 'project'), '016.write');
      await s.save();
      await p.setString('sig', await signer.sign('qa-version'));
      await p.setString(
          'capsule',
          await P2CapsuleCodec.seal(
              state: {'plan': 'demo'}, passphrase: pass, cipher: cipher));
      await p.setBool('ready', true);
      debugPrint('LUMO1100 READY');
    } else {
      check(
          s.exportMemoriesJson().contains('qa-memory') &&
              !(p.getString('pocket_agent_memory_vault_v1') ?? 'qa-memory')
                  .contains('qa-memory'),
          '016.read');
      check(await s.removeMemory(s.memories.single.id), '016.delete');
      check(
          s.restoreCheckpoint(s.taskCheckpoints.single)?.messages.length == 1 &&
              s.sessionById('source')?.messages.length == 2,
          '017');
      check(
          s.pocketApps.single.state.values.single == 17 &&
              !s.addPocketComponent(s.pocketApps.single.id, 'script'),
          '019');
      final plan = s.taskPlans.single;
      check(
          plan.status == 'active' &&
              s.sessionById(plan.sourceSessionId)?.messages.first.id ==
                  plan.sourceMessageId,
          '020');
      check(await signer.verify('qa-version', p.getString('sig')!), '026');
      final state = await P2CapsuleCodec.open(
          capsule: p.getString('capsule')!, passphrase: pass, cipher: cipher);
      check(state['plan'] == 'demo', '029');
      await s.save();
      for (final k in p.getKeys().toList()) {
        await p.remove(k);
      }
      debugPrint('LUMO1100 DONE');
    }
  } catch (e, st) {
    debugPrint(
        'LUMO1100 FAIL ${e.runtimeType} ${st.toString().split("\n").first}');
  }
}
