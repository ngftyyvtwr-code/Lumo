// Synthetic acceptance harness. Build separately with -t test/k80_acceptance.dart.
// Does not load the original Flutter preferences or use the user's model keys.
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_agent/capsule_import.dart';
import 'package:pocket_agent/flow_compiler.dart';
import 'package:pocket_agent/focus_mode_bridge.dart';
import 'package:pocket_agent/p2_capabilities.dart';
import 'package:pocket_agent/pages/chat_page.dart';
import 'package:pocket_agent/pages/p2_capabilities_page.dart';
import 'package:pocket_agent/permission_policy.dart';
import 'package:pocket_agent/phone_control.dart';
import 'package:flutter/services.dart';
import 'package:pocket_agent/skill_release.dart';
import 'package:pocket_agent/skills.dart';
import 'package:pocket_agent/skydive/dsl.dart';
import 'package:pocket_agent/skydive/executor.dart';
import 'package:pocket_agent/store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'k80_link.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kDebugMode) return;
  await PhoneControlChannel.keepOn(true);
  SharedPreferences.setPrefix('lumo_qa_1229_k80.');
  final prefs = await SharedPreferences.getInstance();
  final store = AppStore();
  await store.load();
  store.onboardingDone = true;
  store.askPermissionsOnLaunch = false;
  store.setWatchAutoSync(false);
  await store.save(requireWrite: true);
  runApp(MaterialApp(
      theme: ThemeData(
          colorSchemeSeed: const Color(0xff5936b4), useMaterial3: true),
      home: Checks(store, prefs)));
}

class PhoneControlChannel {
  static const channel = MethodChannel('pocket_agent/accessibility');
  static Future<void> keepOn(bool value) async {
    try {
      await channel.invokeMethod<bool>('qaKeepScreenOn', {'enabled': value});
    } catch (_) {}
  }
}

class Checks extends StatefulWidget {
  final AppStore store;
  final SharedPreferences prefs;
  const Checks(this.store, this.prefs, {super.key});
  @override
  State<Checks> createState() => _ChecksState();
}

class _ChecksState extends State<Checks> with WidgetsBindingObserver {
  AppStore get store => widget.store;
  SharedPreferences get prefs => widget.prefs;
  bool busy = false;
  int hit = 0;
  String line = '就绪';
  int pauses = 0;
  int stops = 0;
  bool ownTask = false;
  Timer? cleanup;
  Timer? focusCleanup;
  bool ownFocus = false;

  void log(String s) {
    debugPrint('LUMO_K80 $s');
    if (mounted) setState(() => line = s);
  }

  void check(bool ok, String id) {
    log('$id ${ok ? 'PASS' : 'FAIL'}');
    if (!ok) throw StateError(id);
  }

  Future<void> run(String id, Future<void> Function() fn) async {
    if (busy) return;
    setState(() => busy = true);
    log('$id start');
    try {
      await fn();
      log('$id finished');
    } catch (e, st) {
      final src = RegExp(r'(?:k80_acceptance|k80_link)\.dart:\d+')
          .firstMatch(st.toString())
          ?.group(0);
      log('$id FAIL type=${e.runtimeType} at=$src');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    PhoneControl.addControlListener(control);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(run('state', state));
    });
  }

  void control(Map<String, dynamic> e) {
    if (e['type'] == 'pauseChanged') {
      pauses++;
      log('011 paused=${e['paused'] == true} events=$pauses');
    }
    if (e['type'] == 'stopTask') {
      stops++;
      log('011 stop=true count=$stops');
      unawaited(stopTask());
    }
  }

  @override
  void didChangeMetrics() {
    final view = WidgetsBinding.instance.platformDispatcher.views.first;
    debugPrint(
        'LUMO_K80 012 window=${view.physicalSize.width.round()}x${view.physicalSize.height.round()}');
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    PhoneControl.removeControlListener(control);
    unawaited(PhoneControlChannel.keepOn(false));
    if (ownFocus) unawaited(stopFocus());
    if (ownTask) unawaited(stopTask());
    super.dispose();
  }

  P2EvolutionLedger ledger() => P2EvolutionLedger(
      prefs: prefs,
      signer: P2EvolutionSigner(
          prefs: prefs,
          encryptSecret: PhoneControl.encryptSecret,
          decryptSecret: PhoneControl.decryptSecret));
  Future<void> state() async {
    final st = await PhoneControl.status();
    final perm = await PhoneControl.permissionStatus();
    final island = await FocusModeBridge.getIslandStatus();
    log('state enabled=${st.enabled} running=${st.running} notify=${perm.notifications} overlay=${perm.overlay}');
    log('011 protocol=${island['protocolVersion']} islandSupported=${island['islandSupported']} focusPermission=${island['focusPermission']}');
    if (await FocusModeBridge.isRunning()) await readFocus();
    final l = ledger();
    await l.load();
    final current = store.findSkill('qa-version');
    final restored = store.taskPlans
        .where(
            (plan) => plan.title.startsWith('合成迁移 ') && plan.status == 'done')
        .length;
    log('reopen 026 records=${l.entries.length} valid=${!l.corrupt} revision=${revision(current)} enabled=${current?.enabled} uses=${current?.useCount} 029 restored=$restored');
  }

  int revision(SkillItem? skill) => skill?.dsl == 'wait 10 ; noop'
      ? 1
      : skill?.dsl == 'wait 20 ; noop'
          ? 2
          : 0;
  Future<void> local() async {
    final flow = FlowCompiler.compile('打开系统设置，等待半秒');
    final dsl = flow.map((e) => e.toDsl()).join(' ; ');
    check(store.saveSkill(name: 'qa-flow', dsl: dsl, title: '设置恢复验证').ok,
        '013 compiled');
    final report = SkillForge.test(
        name: 'qa-safe',
        title: '合成等待',
        dsl: 'wait 1500 ; noop',
        parameters: {},
        cases: const [SkillForgeCase('local', {})]);
    if (store.findSkill('qa-safe') == null) {
      await SkillRelease.enableTested(
          store: store, report: report, reviewedSnapshot: null);
    }
    final skill = store.findSkill('qa-safe')!;
    check(report.passed && skill.enabled, '025 candidate');
    final permit =
        await SkillRunPermit.open(skill, {}, () => store.findSkill(skill.id));
    final flag = Completer<void>();
    final exec = DslExecutor(
        shouldStop: () => permit.revoked,
        onProgress: (_) {
          if (!flag.isCompleted) flag.complete();
        });
    final result = exec.submit(permit.batch);
    await flag.future;
    final reg = PluginQuarantineRegistry(prefs);
    await reg.quarantine(skill.id, '合成撤销');
    final outcome = await result;
    check(outcome.acks.length == 1 && outcome.acks.first.code == 'E11',
        '028 revoked mid_wait no_next_action');
    await reg.restoreAfterReview(skill.id);
    final fresh =
        await SkillRunPermit.open(skill, {}, () => store.findSkill(skill.id));
    check(!fresh.revoked && permit.revoked, '028 fresh_only');
    if (store.findSkill('qa-version') == null) {
      store.upsertSkill(SkillItem(
          id: 'qa-version',
          name: 'qa-version',
          title: '本机合成技能',
          desc: '只等待，不操作手机',
          dsl: 'noop',
          enabled: false,
          useCount: 4,
          okCount: 3,
          failCount: 1));
    }
    final target = store.findSkill('qa-version')!;
    store.skills.remove(target);
    store.skills.insert(0, target);
    await store.save(requireWrite: true);
    final l = ledger();
    await l.load();
    check(!l.corrupt, '026 ledger integrity');
    if (l.entries.isEmpty) {
      await l.addDraft(
          SkillItem.fromJson(target.toJson())..dsl = 'wait 10 ; noop');
    } else if (l.entries.length == 1 &&
        l.entries.single.status == 'approved' &&
        revision(target) == 1) {
      await l.addDraft(
          SkillItem.fromJson(target.toJson())..dsl = 'wait 20 ; noop',
          parentId: l.entries.single.id);
    }
    final mirror = AppStore();
    await mirror.load();
    final persisted = mirror.findSkill('qa-flow')!;
    final replay = await SkillRunPermit.open(
        persisted, {}, () => mirror.findSkill(persisted.id));
    check(replay.batch.raw == dsl && replay.batch.actions.length == 2,
        '013 stored_reloaded_verified');
    log('026 records=${l.entries.length} draft=${l.entries.first.status == 'draft'}');
  }

  Future<void> inspectRevision() async {
    final mirror = AppStore();
    await mirror.load();
    final l = ledger();
    await l.load();
    final item = mirror.findSkill('qa-version')!;
    final active = l.entries
        .where((e) => e.status == 'approved' && item.dsl == e.dsl)
        .firstOrNull;
    check(
        !l.corrupt &&
            active != null &&
            await l.verify(active) &&
            item.useCount == 4 &&
            !item.enabled &&
            item.failCount == 1 &&
            item.okCount == 3,
        '026 active_revision=${revision(item)} records=${l.entries.length} metadata');
    check((await l.signedReplacement(active!, item)).dsl == item.dsl,
        '026 signed_replacement');
    if (mirror.taskPlans.isNotEmpty) {
      final data = CapsuleImportPreview.exportState(mirror,
          plans: true, appearance: false);
      check((data['plans'] as List).isNotEmpty, '029 saved_plans');
    }
  }

  Future<void> readFocus() async {
    final r = await FocusModeBridge.resourceStatus();
    final paused = await FocusModeBridge.isPaused();
    final status = await FocusModeBridge.deliveryStatus();
    log('007 running=${await FocusModeBridge.isRunning()} paused=$paused capture=${await FocusModeBridge.captureMode()} mode=${r['mode']} ms=${r['intervalMs']} frames=${r['frames']} checks=${r['checks']} pauseReason=${status.contains('锁定') ? 'screen' : status.contains('无障碍') ? 'accessibility' : paused ? 'manual' : 'none'}');
  }

  Future<void> stopFocus() async {
    focusCleanup?.cancel();
    if (ownFocus) await FocusModeBridge.stop();
    ownFocus = false;
    for (var k = 0; k < 20 && await FocusModeBridge.isRunning(); k++) {
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    check(!await FocusModeBridge.isRunning(), '007 stopped');
  }

  Future<void> focus({bool hold = false, bool projection = false}) async {
    if (await FocusModeBridge.isRunning()) {
      await readFocus();
      return;
    }
    if (!projection)
      check((await PhoneControl.status()).ready, '007 accessibility_ready');
    await FocusModeBridge.setCapturePreference(
        projection ? 'projection' : 'accessibility');
    await FocusModeBridge.syncEnabled(false);
    try {
      check(await FocusModeBridge.start(), '007 start_accepted');
      ownFocus = true;
      for (var k = 0; k < 40 && !await FocusModeBridge.isRunning(); k++) {
        await Future<void>.delayed(const Duration(milliseconds: 125));
      }
      await FocusModeBridge.syncEnabled(false);
      check(
          await FocusModeBridge.isRunning() &&
              !await FocusModeBridge.isPaused(),
          '007 running');
      await Future<void>.delayed(const Duration(milliseconds: 950));
      await readFocus();
      if (hold) {
        focusCleanup =
            Timer(const Duration(minutes: 3), () => unawaited(stopFocus()));
        return;
      }
      await FocusModeBridge.setPaused(true);
      check(await FocusModeBridge.isPaused(), '007 pause');
      await readFocus();
      final baseline = await FocusModeBridge.resourceStatus();
      await Future<void>.delayed(const Duration(milliseconds: 5400));
      final after = await FocusModeBridge.resourceStatus();
      check(
          baseline['checks'] == after['checks'] &&
              baseline['frames'] == after['frames'] &&
              after['intervalMs'] == 0,
          '005 paused_zero_ticks');
      await FocusModeBridge.setPaused(false);
      await Future<void>.delayed(const Duration(milliseconds: 800));
      check(
          !await FocusModeBridge.isPaused() &&
              await FocusModeBridge.isRunning(),
          '007 resumed');
      await readFocus();
      if (!projection) {
        final start = await FocusModeBridge.resourceStatus();
        await Future<void>.delayed(const Duration(seconds: 11));
        final end = await FocusModeBridge.resourceStatus();
        final count = (end['checks'] as int) - (start['checks'] as int);
        check(count >= 1 && count <= 3 && end['frames'] == 0,
            '005 idle_11s checks=$count frames=${end['frames']}');
      }
    } finally {
      if (!hold && ownFocus) await stopFocus();
      await FocusModeBridge.setCapturePreference('accessibility');
    }
  }

  Future<void> revoke() async {
    final allowed = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
                title: const Text('关闭调试服务'),
                content: const Text('仅关闭 Lumo debug 无障碍。原版保持不变。'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c, false),
                      child: const Text('取消')),
                  FilledButton(
                      onPressed: () => Navigator.pop(c, true),
                      child: const Text('关闭调试服务'))
                ]));
    if (allowed != true) return;
    final sw = Stopwatch()..start();
    final result = await PhoneControl.disableOwnAccessibility();
    log('002 disable confirmed=$result elapsedMs=${sw.elapsedMilliseconds}');
    if (ownFocus) {
      await readFocus();
      check(await FocusModeBridge.isPaused(), '007 revoked_paused');
      await FocusModeBridge.setPaused(false);
      check(await FocusModeBridge.isPaused(), '007 revoked_cannot_resume');
      await stopFocus();
    }
  }

  Future<void> guarded({required bool external}) async {
    check((await PhoneControl.status()).ready, '008 accessibility');
    final stable = hit;
    final policy =
        PermissionPolicy(mode: permWorkspace, phoneConfirm: phoneConfirmEvery);
    var prompted = false;
    var accepted = false;
    String level = '';
    final exec = DslExecutor(
        autoApproveAll: !external,
        policyDecide: (verb, phone, read, level, allowed) => policy.decide(
            level: level,
            safetyAllowed: allowed,
            isPhone: phone,
            readOnlyAction: read),
        confirm: (action, safety) async {
          level = safety.level;
          prompted = true;
          log('008 prompt level=$level external=$external');
          if (!mounted) return false;
          accepted = await showDialog<bool>(
                  context: context,
                  barrierDismissible: false,
                  builder: (c) => AlertDialog(
                          title: Text('技能步骤确认（$level）'),
                          content: Text(external
                              ? '仅打开系统设置，不修改任何设置。'
                              : '仅点击本页的模拟按钮，计数加一。没有实际授权或付款。'),
                          actions: [
                            TextButton(
                                onPressed: () => Navigator.pop(c, false),
                                child: const Text('拒绝')),
                            FilledButton(
                                onPressed: () => Navigator.pop(c, true),
                                child: const Text('允许一次'))
                          ])) ??
              false;
          await Future<void>.delayed(const Duration(milliseconds: 420));
          return accepted;
        },
        guardAction: (a) async {
          final current = await PhoneControl.foregroundAppInfo();
          if (current['current'] != 'com.pocketagent.pocket_agent.debug')
            return {'code': 'E07'};
          if (external && a.verb == 'open' && a.text == 'com.android.settings')
            return null;
          if (!external &&
              a.verb == 'tap' &&
              mounted &&
              ModalRoute.of(this.context)?.isCurrent == true &&
              WidgetsBinding.instance.lifecycleState ==
                  AppLifecycleState.resumed) return null;
          return {'code': 'E07'};
        });
    final DslBatch batch;
    if (external) {
      final sk = store.findSkill('qa-flow')!;
      batch = (await SkillRunPermit.open(sk, {}, () => store.findSkill(sk.id)))
          .batch;
    } else {
      batch = DslParser.parse('tap "模拟账户授权" ttl=3000');
    }
    final out = await exec.submit(batch);
    await Future<void>.delayed(const Duration(milliseconds: 350));
    final codes = out.acks.map((e) => e.code).join(',');
    log('008 level=$level prompt=$prompted accepted=$accepted codes=$codes external=$external delta=${hit - stable} verified=${out.acks.firstOrNull?.detail['verified'] == true}');
    check(
        prompted &&
            (external || level == 'L3') &&
            (accepted
                ? out.acks.every((e) => e.isOk) &&
                    (external
                        ? out.acks.first.detail['verified'] == true
                        : hit - stable == 1)
                : codes == 'E11' && hit == stable),
        '008 confirm_gate');
  }

  Future<void> task() async {
    if (ownTask) {
      await stopTask();
      return;
    }
    final ok = await PhoneControl.startTaskService(
        token: 'qa_k80_local',
        text: '合成任务 1/2',
        overlay: false,
        miniWindow: true);
    ownTask = ok;
    if (!ok) {
      log('011 task_start=false');
      return;
    }
    cleanup = Timer(const Duration(seconds: 120), () => unawaited(stopTask()));
    log('011 task_started=true');
    await Future<void>.delayed(const Duration(seconds: 4));
    if (ownTask)
      await PhoneControl.updateTaskService('合成任务 2/2', overlay: false);
  }

  Future<void> stopTask() async {
    cleanup?.cancel();
    if (ownTask) await PhoneControl.stopTaskService();
    ownTask = false;
    log('011 task_stopped');
  }

  Future<void> settings() async {
    await PhoneControl.openAccessibilitySettingsAwait();
    await state();
  }

  Widget button(String title, Future<void> Function() action) =>
      FilledButton.tonal(
          onPressed: busy ? null : () => run(title, action),
          child: Text(title));
  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('Lumo · 合成验收')),
      body: SafeArea(
          child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              children: [
            const Text('调试数据独立保存。仅对合成内容进行验证。'),
            SizedBox(
                height: 60,
                child: Text(line,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12))),
            FilledButton(
                onPressed: () => setState(() => hit++),
                child: const Text('模拟账户授权')),
            Wrap(spacing: 7, runSpacing: 1, children: [
              button('设备状态', state),
              button('本机验证', local),
              button('电脑往返', () => checkComputer(store, log)),
              button('版本审核', () async {
                await Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => SkillEvolutionPage(store: store)));
              }),
              button('核对版本', inspectRevision),
              button('无障碍设置', settings),
              button('专注循环', () => focus()),
              button('保持专注', () => focus(hold: true)),
              button('查看专注', readFocus),
              button('停止专注', stopFocus),
              button('恢复识别', () async {
                await FocusModeBridge.setPaused(false);
                await readFocus();
              }),
              button('模拟确认', () => guarded(external: false)),
              button('打开系统设置', () => guarded(external: true)),
              button('关闭调试授权', revoke),
              button('任务小窗', task),
              button('双工作区', () async {
                await Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => ChatPage(
                            store: store, session: store.currentSession!)));
              }),
              button('共享屏幕循环', () => focus(projection: true)),
              button('通知授权', () async {
                await FocusModeBridge.requestNotificationPermission();
                await state();
              }),
              button('系统岛验证', () async {
                final r = await PhoneControl.previewHyperIsland();
                log('011 native_sent=${r['sentOk'] == true} osActive=${r['active'] == true} canTest=${r['canTest'] == true}');
              }),
              button('清理合成数据', () async {
                if (ownFocus) await stopFocus();
                if (ownTask) await stopTask();
                await store.save(requireWrite: true);
                for (final key in prefs.getKeys().toList()) {
                  await prefs.remove(key);
                }
                check(prefs.getKeys().isEmpty, 'cleanup prefs');
              }),
            ]),
          ])));
}
