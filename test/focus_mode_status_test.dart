import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/store.dart';
import 'package:pocket_agent/widgets/focus_mode_card.dart';

const _focusChannel = MethodChannel('com.pocketagent.pocket_agent/focus_mode');

void main() {
  String reason = '';
  late bool paused;
  late bool? requestedPaused;

  setUp(() {
    paused = true;
    reason = '';
    requestedPaused = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_focusChannel, (call) async {
      switch (call.method) {
        case 'isRunning':
          return true;
        case 'isPaused':
          return paused;
        case 'deliveryStatus':
          return paused ? reason : 'synthetic active status';
        case 'resourceStatus':
          return {
            'mode': paused ? 'safe' : 'saving',
            'intervalMs': paused ? 0 : 5000,
            'reason': paused ? reason : '电量偏低'
          };
        case 'captureMode':
          return 'accessibility';
        case 'getIslandStatus':
          return <String, Object?>{
            'protocolVersion': 1,
            'islandSupported': true,
            'focusPermission': true,
            'notificationsEnabled': true,
            'runtimePermissionGranted': true,
          };
        case 'setPaused':
          final args = call.arguments as Map<Object?, Object?>;
          requestedPaused = args['paused'] as bool?;
          paused = requestedPaused ?? paused;
          return 'ok';
        default:
          return null;
      }
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_focusChannel, null);
  });

  testWidgets('paused state and resume control remain visible', (tester) async {
    tester.view.physicalSize = const Size(800, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(child: FocusModeCard(store: AppStore())),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('已暂停识别，可从手机或手环继续'), findsOneWidget);
    expect(find.text('继续识别'), findsOneWidget);
    expect(find.text('暂停识别'), findsNothing);
  });

  testWidgets(
      'resume sends an explicit unpause request through the mock bridge',
      (tester) async {
    tester.view.physicalSize = const Size(800, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(child: FocusModeCard(store: AppStore())),
      ),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('继续识别'));
    await tester.pumpAndSettle();

    expect(requestedPaused, isFalse);
    expect(paused, isFalse);
    expect(find.text('synthetic active status'), findsOneWidget);
    expect(find.textContaining('节能模式 · 最短采样间隔 5.0 秒 · 电量偏低'), findsOneWidget);
  });

  testWidgets('007 shows why reading stopped and does not promise an island',
      (tester) async {
    reason = '屏幕已关闭或锁定，请解锁后手动继续';
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: FocusModeCard(store: AppStore())))));
    await tester.pumpAndSettle();
    expect(find.text(reason), findsOneWidget);
    expect(find.text('暂停期间不采集屏幕'), findsOneWidget);
    expect(find.textContaining('实际显示由系统决定'), findsOneWidget);
    expect(requestedPaused, isNull);
  });
}
