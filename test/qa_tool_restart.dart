import 'package:flutter/services.dart';
import 'package:pocket_agent/phone_control.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/store.dart';
import 'package:pocket_agent/skydive/dsl.dart';
import 'package:pocket_agent/skydive/executor.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MaterialApp(
      home: Scaffold(
          backgroundColor: Color(0xff00d9ad),
          body: SafeArea(child: Text('Lumo · 任务恢复测试')))));
  SharedPreferences.setPrefix('qa1125.recovery.');
  final prefs = await SharedPreferences.getInstance();
  final store = AppStore();
  await store.load();
  final stage = prefs.getInt('stage') ?? 0;
  if (stage == 0) {
    const bridge = MethodChannel('qa1125');
    bool lost = false;
    void listener(PhoneControlStatus status) {
      if (shouldStopForAccessibilityLoss(status: status, taskActive: true))
        lost = true;
    }

    for (var i = 0; i < 20 && !(await PhoneControl.status()).ready; i++) {
      await Future.delayed(const Duration(milliseconds: 500));
    }
    if ((await PhoneControl.status()).ready) {
      PhoneControl.addAccessibilityListener(listener);
      final r = DslExecutor(shouldStop: () => lost)
          .submit(DslParser.parse('wait 5000 ; noop'));
      await Future.delayed(const Duration(milliseconds: 1000));
      final sw = Stopwatch()..start();
      final requested = await bridge.invokeMethod('revoke');
      final result = await r;
      debugPrint(
          'RESUME1125 request=$requested lost=$lost elapsedMs=${sw.elapsedMilliseconds} codes=${result.acks.map((a) => a.code).join(",")} finished=${result.finished}');
      PhoneControl.removeAccessibilityListener(listener);
    } else {
      debugPrint('RESUME1125 notReady');
    }
    final s = store.createSession();
    s.messages.add(ChatMessage(
        id: 'qa',
        role: 'assistant',
        toolCall: ToolCallInfo(id: 'c1', name: 'wait', arguments: '{}'),
        toolStatus: 'executing'));
    await store.save(requireWrite: true);
    await prefs.setInt('stage', 1);
    final pending = DslExecutor().submit(DslParser.parse(
        'wait 5000 ; wait 5000 ; wait 5000 ; wait 5000 ; noop'));
    debugPrint('RESUME1125 RUNNING');
    await pending;
    debugPrint('RESUME1125 EXPIRED');
    return;
  }
  final s = store.sessionById(store.currentSessionId!)!;
  final ok = s.messages.length == 2 &&
      s.messages.first.toolStatus == 'interrupted' &&
      s.messages.last.role == 'tool' &&
      s.messages.last.toolCallId == 'c1';
  debugPrint(
      'RESUME1125 stage=$stage recovered=$ok count=${s.messages.length}');
  if (stage == 1) {
    final fresh = await DslExecutor().submit(DslParser.parse('noop'));
    await store.save(requireWrite: true);
    await prefs.setInt('stage', 2);
    debugPrint('RESUME1125 fresh=${fresh.acks.single.isOk}');
  } else {
    await store.save();
    for (final key in prefs.getKeys().toList()) {
      await prefs.remove(key);
    }
    debugPrint('RESUME1125 CLEAN');
  }
}
