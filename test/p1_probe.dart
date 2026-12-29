import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> probe(void Function(String) log) async {
  void check(bool ok, String label) {
    if (!ok) throw StateError(label);
  }

  SharedPreferences.setMockInitialValues({});
  Future<AppStore> read() async {
    final s = AppStore();
    await s.load();
    return s;
  }

  final s = await read();
  final source = ChatSession(
      id: 'synthetic',
      messages: [ChatMessage(id: 'm1', role: 'user', content: 'first')]);
  s.sessions.add(source);
  final cp = s.createCheckpoint(source)!;
  source.messages.add(ChatMessage(id: 'm2', role: 'user', content: 'second'));
  final a = s.createPocketApp('A')!, b = s.createPocketApp('B')!;
  final cid = a.components.last.id;
  check(
      !s.addPocketComponent(a.id, 'script') &&
          !s.setPocketAppData(b.id, cid, 10),
      'sandbox');
  check(
      s.setPocketAppData(a.id, cid, 9) && s.renamePocketApp(a.id, 'A2', 'demo'),
      'write');
  final plan = s.createTaskPlan(
      title: 'QA',
      sourceType: 'conversation',
      sourceMessageId: 'm1',
      sourceSessionId: source.id)!;
  for (final st in ['active', 'paused', 'active', 'done']) {
    check(s.updateTaskPlanStatus(plan.id, st), 'flow');
  }
  check(
      !s.updateTaskPlanStatus(plan.id, 'invalid') &&
          s.updateTaskPlanNextStep(plan.id, 'next'),
      'state');
  await s.save();
  final r = await read();
  final p = r.taskPlanById(plan.id)!;
  check(
      p.sourceMessageId == 'm1' &&
          p.sourceSessionId == source.id &&
          p.events.length == 6 &&
          p.status == 'done' &&
          p.nextStep == 'next',
      'plan reload');
  log('020 PASS');
  check(
      r.pocketAppById(a.id)!.state[cid] == 9 &&
          r.pocketAppById(a.id)!.name == 'A2' &&
          r.pocketAppById(b.id)!.state.values.single == 0,
      'isolation');
  check(r.removePocketApp(a.id) && r.pocketAppById(b.id) != null, 'remove');
  log('019 PASS');
  final saved = r.taskCheckpoints.single;
  final branch = r.restoreCheckpoint(saved)!;
  final original = r.sessionById(source.id)!;
  check(
      saved.id == cp.id &&
          branch.messages.single.content == 'first' &&
          original.messages.length == 2,
      'replay');
  original.messages.first.content = 'changed';
  check(
      r.restoreCheckpoint(saved) == null &&
          branch.messages.single.content == 'first',
      'integrity');
  log('017 PASS');
  check(await r.addMemory('vault-synthetic', layer: 'project'), 'vault write');
  check(await r.addMemory('vault-synthetic', layer: 'fact'), 'second layer');
  await r.compactMemories();
  final prefs = await SharedPreferences.getInstance();
  final raw = prefs.getString('pocket_agent_memory_vault_v1')!;
  check(raw.contains('enc1:') && !raw.contains('vault-synthetic'), 'envelope');
  final v = await read();
  check(
      v.memories.length == 2 &&
          v.exportMemoriesJson().contains('vault-synthetic'),
      'layers');
  check(
      await v.moveMemory(v.memories.first.id, 'profile') &&
          await v.removeMemory(v.memories.last.id),
      'delete');
  check((await read()).memories.single.layer == 'profile', 'reload');
  await prefs.setString('pocket_agent_memory_vault_v1', 'broken');
  final locked = await read();
  check(
      locked.memoryVaultLocked &&
          !await locked.addMemory('block') &&
          prefs.getString('pocket_agent_memory_vault_v1') == 'broken',
      'locked');
  log('016 PASS');
}
