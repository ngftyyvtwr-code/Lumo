import 'package:material_ui/material_ui.dart';
import 'package:pocket_agent/action_history.dart';
import 'package:pocket_agent/focus_mode_bridge.dart';
import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/phone_control.dart';
import 'package:pocket_agent/skydive/dsl.dart';
import 'package:pocket_agent/skydive/executor.dart';
import 'package:pocket_agent/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final output = ValueNotifier<String>('P0 真机验收探针\n开始（只用合成数据）');
  void log(String line) {
    output.value = '${output.value}\n$line';
    debugPrint('P0_DEVICE $line');
  }

  PhoneControl.addAccessibilityListener((state) {
    log('LIVE accessibility state: enabled=${state.enabled}, running=${state.running}, seq=${state.seq}');
  });
  PhoneControl.addControlListener((event) {
    if (event['type'] == 'pauseChanged') {
      log('LIVE control event: type=pauseChanged, paused=${event['paused'] == true}');
    }
  });

  runApp(MaterialApp(
    home: Scaffold(
      appBar: AppBar(title: const Text('P0 真机验收探针')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: ValueListenableBuilder<String>(
            valueListenable: output,
            builder: (context, value, _) => SelectableText(value),
          ),
        ),
      ),
    ),
  ));

  () async {
    try {
      final store = AppStore();
      await store.load();
      final sentinel = 'P0_SYNTHETIC_${DateTime.now().microsecondsSinceEpoch}';
      final saved = await store.addMemory(sentinel, layer: 'fact');
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('pocket_agent_memory_vault_v1') ?? '';
      final encrypted = saved &&
          raw.contains('enc1:') &&
          !raw.contains(sentinel) &&
          store.memoryVaultEncrypted;
      final reloaded = AppStore();
      await reloaded.load();
      final matches =
          reloaded.memories.where((m) => m.text == sentinel).toList();
      final record = matches.isEmpty ? null : matches.first;
      log('002 Keystore 合成记忆 round-trip: ${encrypted && record != null ? 'PASS' : 'FAIL'}');
      if (record != null) await reloaded.removeMemory(record.id);

      final permissions = await PhoneControl.permissionStatus();
      log('002 当前 OS 权限只读检查: supported=${permissions.supported}, accessibility=${permissions.accessibility}, running=${permissions.accessibilityRunning}, overlay=${permissions.overlay}, notifications=${permissions.notifications}, battery=${permissions.battery}');

      final running = await FocusModeBridge.isRunning();
      final paused = running ? await FocusModeBridge.isPaused() : false;
      log('007 专注服务只读状态: running=$running, paused=$paused（本探针不启动读屏）');

      final executor = DslExecutor();
      var noopCount = 0;
      final sw = Stopwatch()..start();
      for (var i = 0; i < 500; i++) {
        final result = await executor.submit(DslParser.parse('noop'));
        if (result.acks.length == 1 && result.acks.single.isOk) {
          noopCount++;
        }
      }
      sw.stop();
      log('001/005 本机无副作用 noop 批次: $noopCount/500 PASS, ${sw.elapsedMilliseconds} ms');

      actionHistory.clear();
      final capWatch = Stopwatch()..start();
      for (var i = 0; i < 10000; i++) {
        actionHistory.add(ActionRecord(i, 1, 1, 'synthetic-private', 'raw-secret'));
      }
      capWatch.stop();
      final redacted = actionHistory.records.every(
          (r) => !r.label.contains('synthetic-private') && !r.label.contains('raw-secret'));
      log('005/010 审计压力: 10000 条 / 留存 ${actionHistory.records.length} / ${capWatch.elapsedMilliseconds} ms / 脱敏=${redacted ? 'PASS' : 'FAIL'}');
      actionHistory.clear();

      final after = prefs.getString('pocket_agent_memory_vault_v1') ?? '';
      log('010 合成记忆清理及密文检查: ${!after.contains(sentinel) ? 'PASS' : 'FAIL'}');

      const restartKey = 'p0_device_restart_probe';
      final restartId = prefs.getString(restartKey);
      if (restartId == null) {
        final id = 'P0_SESSION_${DateTime.now().microsecondsSinceEpoch}';
        store.sessions.add(ChatSession(
          id: id,
          title: 'P0 synthetic restart probe',
          messages: [
            ChatMessage(
                id: 'p0-restart-message',
                role: 'user',
                content: 'P0_SYNTHETIC_RESTART_SENTINEL')
          ],
        ));
        await store.save();
        await prefs.setString(restartKey, id);
        log('001/004 已暂存合成会话。需强制停止并重新启动此 debug 探针完成冷启动验证。');
      } else {
        final recovered = store.sessionById(restartId);
        final recoveredOk = recovered?.messages.any(
                (m) => m.content == 'P0_SYNTHETIC_RESTART_SENTINEL') ??
            false;
        store.sessions.removeWhere((s) => s.id == restartId);
        if (store.currentSessionId == restartId) store.currentSessionId = '';
        await store.save();
        await prefs.remove(restartKey);
        log('001/004 强制停止后冷启动恢复合成会话: ${recoveredOk ? 'PASS' : 'FAIL'}（探针数据已清理）');
      }

      log('探针结束。未申请权限、未读取屏幕、未调用模型、未执行手机动作。');
    } catch (error) {
      log('探针异常类型：${error.runtimeType}');
    }
  }();
}
