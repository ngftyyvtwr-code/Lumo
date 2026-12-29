import 'package:material_ui/material_ui.dart';
import 'package:pocket_agent/phone_control.dart';
import 'package:pocket_agent/skydive/dsl.dart';
import 'package:pocket_agent/skydive/executor.dart';
import 'package:pocket_agent/skydive/snapshot.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final lines = ValueNotifier<List<String>>(<String>[
    'P0 权限撤销探针',
    '等待无障碍服务可用；只运行 wait/noop 合成步骤。',
  ]);
  void log(String value) {
    lines.value = <String>[...lines.value, value];
    debugPrint('P0_REVOKE $value');
  }

  var taskActive = false;
  var revoked = false;
  void onStatus(PhoneControlStatus status) {
    if (shouldStopForAccessibilityLoss(
      status: status,
      taskActive: taskActive,
    )) {
      revoked = true;
      log('native revocation received; ready=${status.ready}; seq=${status.seq}');
    }
  }

  PhoneControl.addAccessibilityListener(onStatus);
  runApp(MaterialApp(
    home: Scaffold(
      appBar: AppBar(title: const Text('P0 权限撤销探针')),
      body: ValueListenableBuilder<List<String>>(
        valueListenable: lines,
        builder: (_, values, __) => ListView(
          padding: const EdgeInsets.all(16),
          children: values.map(Text.new).toList(),
        ),
      ),
    ),
  ));

  PhoneControlStatus? initial;
  for (var i = 0; i < 90; i++) {
    initial = await PhoneControl.status();
    if (initial.ready) break;
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
  if (initial?.ready != true) {
    log('FAIL accessibility service did not become ready');
    PhoneControl.removeAccessibilityListener(onStatus);
    return;
  }

  final executor = DslExecutor(
    shouldStop: () => revoked,
    onProgress: (progress) => log('step=$progress'),
  )..debugSetSnapshot(UiSnapshot.fromDump(
      <String, dynamic>{'package': 'synthetic', 'w': 1, 'h': 1, 'nodes': []},
      1));
  taskActive = true;
  log('task started; revoke accessibility during the 20-second wait');
  final result = await executor
      .submit(DslParser.parse('wait 5000 ; wait 5000 ; wait 5000 ; wait 5000 ; noop'))
      .timeout(const Duration(seconds: 25));
  taskActive = false;

  final passed = revoked &&
      result.acks.isNotEmpty &&
      result.acks.length <= 4 &&
      result.acks.last.code == 'E11' &&
      !result.finished;
  final firstCode = result.acks.isEmpty ? 'none' : result.acks.first.code;
  log('result=${passed ? 'PASS' : 'FAIL'} revoked=$revoked '
      'acks=${result.acks.length} first=$firstCode '
      'finished=${result.finished}');
  PhoneControl.removeAccessibilityListener(onStatus);
}
