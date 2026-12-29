import 'package:material_ui/material_ui.dart';
import 'package:pocket_agent/phone_control.dart';
import 'p1_probe.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final lines = ValueNotifier<String>('Lumo QA');
  void log(String text) {
    lines.value += '\n$text';
    debugPrint('P1QA $text');
  }

  runApp(MaterialApp(
      home: Scaffold(
          body: Center(
              child: ValueListenableBuilder<String>(
                  valueListenable: lines, builder: (c, s, _) => Text(s))))));
  try {
    await probe(log);
  } catch (e) {
    log('FAIL $e');
  }
  final island = await PhoneControl.hyperIslandStatus();
  log('focus=${island["focus"]} canTest=${island["canTest"]}');
  log('voice=${await PhoneControl.hasSpeechActivity()}');
  if (await PhoneControl.startTaskService(
      token: 'qa-local', text: 'P1 QA 1/2', overlay: false, miniWindow: true)) {
    log('task started');
    await Future.delayed(const Duration(seconds: 8));
    await PhoneControl.updateTaskService('P1 QA 2/2', overlay: false);
    await Future.delayed(const Duration(seconds: 100));
    await PhoneControl.stopTaskService();
  }
}
