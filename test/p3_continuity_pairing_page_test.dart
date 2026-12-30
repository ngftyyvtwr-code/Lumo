import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:pocket_agent/pages/continuity_pairing_page.dart';
import 'package:pocket_agent/pages/checkpoints_page.dart';
import 'package:pocket_agent/pages/settings_page.dart';
import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/store.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const identityChannel = MethodChannel('pocket_agent/continuity_identity');
  const deviceId = 'dev_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(identityChannel, (call) async {
      if (call.method == 'currentDeviceId') return deviceId;
      throw MissingPluginException();
    });
  });

  tearDown(() => TestDefaultBinaryMessengerBinding
      .instance.defaultBinaryMessenger
      .setMockMethodCallHandler(identityChannel, null));

  testWidgets('pairing entry shows invitation choices and trusted devices',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(home: ContinuityPairingPage()));
    await tester.pumpAndSettle();

    expect(find.text('用两台设备上的短码完成配对'), findsOneWidget);
    expect(find.text('在这台设备显示配对码'), findsOneWidget);
    expect(find.text('扫描另一台设备的配对码'), findsOneWidget);
    expect(find.text('还没有配对设备。'), findsOneWidget);
  });

  testWidgets('initiating pairing renders a one-time QR', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: ContinuityPairingPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('在这台设备显示配对码'));
    await tester.pumpAndSettle();

    expect(find.text('让另一台设备扫描'), findsOneWidget);
    expect(find.byType(QrImageView), findsOneWidget);
    expect(find.text('扫描回应码'), findsOneWidget);
    expect(find.byType(MobileScanner), findsNothing);
  });

  testWidgets('paired checkpoint import entry is visible', (tester) async {
    await tester.pumpWidget(
      MaterialApp(home: ContinuityPairingPage(store: AppStore())),
    );
    await tester.pumpAndSettle();

    expect(find.text('导入加密检查点'), findsOneWidget);
  });

  testWidgets('settings opens the pairing page', (tester) async {
    await tester.pumpWidget(MaterialApp(home: SettingsPage(store: AppStore())));
    await tester.pumpAndSettle();
    await tester.tap(find.text('配对可信设备'));
    await tester.pumpAndSettle();

    expect(find.text('用两台设备上的短码完成配对'), findsOneWidget);
  });

  testWidgets('checkpoint actions expose encrypted paired-device export',
      (tester) async {
    final store = AppStore();
    final session = ChatSession(
      id: 'session_qa',
      title: 'Synthetic transfer',
      messages: [
        ChatMessage(id: 'message_qa', role: 'user', content: 'synthetic'),
      ],
    );
    store.sessions.add(session);
    store.currentSessionId = session.id;
    expect(store.createCheckpoint(session, label: 'P3 QA'), isNotNull);

    await tester.pumpWidget(
      MaterialApp(home: CheckpointsPage(store: store, session: session)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();

    expect(find.text('加密导出到配对设备'), findsOneWidget);
  });
}
