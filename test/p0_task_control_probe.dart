import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pocket_agent/phone_control.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final lines = ValueNotifier<List<String>>(<String>['P0 合成任务控制探针']);

  void log(String value) {
    lines.value = <String>[...lines.value, value];
    debugPrint('P0_TASK $value');
  }

  PhoneControl.addControlListener((event) {
    final type = event['type']?.toString() ?? '';
    if (type == 'pauseChanged') {
      log('native event pauseChanged paused=${event['paused'] == true}');
    } else if (type == 'stopTask') {
      log('native event stopTask received');
      unawaited(() async {
        await PhoneControl.stopTaskService();
        log('synthetic task service stopped');
      }());
    }
  });

  runApp(MaterialApp(
    home: Scaffold(
      appBar: AppBar(title: const Text('P0 合成任务控制探针')),
      body: SafeArea(
        child: ValueListenableBuilder<List<String>>(
          valueListenable: lines,
          builder: (context, values, _) => ListView(
            padding: const EdgeInsets.all(20),
            children: values.map(Text.new).toList(),
          ),
        ),
      ),
    ),
  ));

  () async {
    try {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final notificationsGranted = await PhoneControl.requestNotifications();
      log('notification permission granted=$notificationsGranted');
      if (!notificationsGranted) return;
      final started = await PhoneControl.startTaskService(
        token: 'P0_SYNTHETIC_TASK_20261228',
        text: 'P0合成任务暂停停止验收',
        overlay: false,
        miniWindow: false,
      );
      log('startTaskService=$started overlay=false synthetic=true');
      if (!started) return;
      await Future<void>.delayed(const Duration(seconds: 180));
      await PhoneControl.stopTaskService();
      log('synthetic task service stopped by timeout cleanup');
    } catch (error) {
      log('probe error type=${error.runtimeType}');
      await PhoneControl.stopTaskService();
    }
  }();
}
