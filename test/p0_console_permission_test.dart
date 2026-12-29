import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/pages/skydive_console.dart';
import 'package:pocket_agent/permission_policy.dart';
import 'package:pocket_agent/store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('pocket_agent/accessibility');
  final messenger = TestWidgetsFlutterBinding.instance.defaultBinaryMessenger;
  var openCalls = 0;

  setUp(() {
    openCalls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'dump':
          return jsonEncode({
            'ok': true,
            'package': 'com.example.home',
            'w': 1080,
            'h': 2400,
            'nodes': [
              {
                'i': 0,
                'text': 'home',
                'bounds': [0, 0, 100, 100]
              }
            ],
          });
        case 'openApp':
          openCalls++;
          return jsonEncode({'ok': true, 'package': 'com.android.settings'});
        case 'foregroundApp':
          return jsonEncode({'current': 'com.android.settings'});
        default:
          return null;
      }
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  Future<void> mountAndSubmit(WidgetTester tester, AppStore store) async {
    await tester.pumpWidget(MaterialApp(
      home: SkydiveConsolePage(store: store),
    ));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byType(TextField), 'open "com.android.settings"');
    await tester.tap(find.text('提交执行'));
    await tester.pumpAndSettle();
  }

  testWidgets('仅可查看档的控制台拒绝 open 且不调用原生启动', (tester) async {
    final store = AppStore()..permissionMode = 'readonly';
    await mountAndSubmit(tester, store);

    expect(openCalls, 0);
    expect(find.textContaining('E12'), findsOneWidget);
    expect(find.textContaining('仅可查看'), findsOneWidget);
  });

  testWidgets('会话级只读权限优先于全局完全权限', (tester) async {
    final store = AppStore()
      ..permissionMode = permFull
      ..autoApproveAllTools = true
      ..sessions.add(
          ChatSession(id: 'readonly-session', permissionMode: permReadonly))
      ..currentSessionId = 'readonly-session';
    await mountAndSubmit(tester, store);

    expect(openCalls, 0);
    expect(find.textContaining('E12'), findsOneWidget);
  });

  testWidgets('确认期间权限收紧为只读后，执行前复查会阻止 open', (tester) async {
    final store = AppStore()
      ..permissionMode = permWorkspace
      ..phoneConfirm = phoneConfirmEvery;
    await tester.pumpWidget(MaterialApp(
      home: SkydiveConsolePage(store: store),
    ));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byType(TextField), 'open "com.android.settings"');
    await tester.tap(find.text('提交执行'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);

    store.permissionMode = permReadonly;
    await tester.tap(find.text('允许一次'));
    await tester.pumpAndSettle();

    expect(openCalls, 0);
    expect(find.textContaining('E12'), findsOneWidget);
  });
}
