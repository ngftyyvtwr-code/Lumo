import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:pocket_agent/phone_control.dart';
import 'package:pocket_agent/skydive/dsl.dart';
import 'package:pocket_agent/skydive/executor.dart';
import 'package:pocket_agent/action_history.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const bridge = MethodChannel('qa1125');
  final status = ValueNotifier('请启用 Lumo debug 无障碍后返回');
  void log(String line) {
    debugPrint('QA1125 $line');
    status.value = line;
  }

  runApp(MaterialApp(
      home: Scaffold(
          backgroundColor: const Color(0xffff00ff),
          body: SafeArea(
              child: ValueListenableBuilder<String>(
                  valueListenable: status,
                  builder: (_, v, child) => Text(v))))));
  var active = false, revoked = false;
  final timer = Stopwatch();
  PhoneControl.addAccessibilityListener((s) {
    if (shouldStopForAccessibilityLoss(status: s, taskActive: active)) {
      revoked = true;
      log('loss ms=${timer.elapsedMilliseconds} enabled=${s.enabled} running=${s.running}');
    }
  });
  Future<void> wait(int n) => Future.delayed(Duration(milliseconds: n));
  Future<void> stress() async {
    final e = DslExecutor();
    final sw = Stopwatch()..start();
    int count = 0;
    for (int i = 0; i < 600; i++) {
      for (int j = 0; j < 100; j++) {
        final r = await e.submit(DslParser.parse('noop'));
        if (r.acks.single.isOk) count++;
      }
      if ((i + 1) % 30 == 0)
        debugPrint(
            'QA1125 stress seconds=${sw.elapsed.inSeconds} ok=$count retained=${actionHistory.records.length}');
      await wait(1000);
    }
    log('stress done $count');
  }

  unawaited(stress());
  for (int i = 0; i < 900; i++) {
    await wait(1000);
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
        !(await PhoneControl.status()).ready) continue;
    await wait(1300);
    final control = await bridge.invokeMethod('sample');
    log('control=$control');
    if (control == 'notFocused') continue;
    await bridge.invokeMethod('protect');
    await wait(1800);
    log('protected=${await bridge.invokeMethod("sample")}');
    final e = DslExecutor(shouldStop: () => revoked);
    active = true;
    final run = e.submit(DslParser.parse('wait 5000 ; noop'));
    await wait(1100);
    timer.start();
    log('revoke requested');
    await bridge.invokeMethod('revoke');
    final r = await run;
    active = false;
    log('revoked=$revoked ms=${timer.elapsedMilliseconds} codes=${r.acks.map((v) => v.code).join(",")} finished=${r.finished}');
    break;
  }
}
