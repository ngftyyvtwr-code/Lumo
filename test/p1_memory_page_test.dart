import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/pages/memory_page.dart';
import 'package:pocket_agent/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _keystoreChannel = MethodChannel('pocket_agent/accessibility');
const _memoryVaultKey = 'pocket_agent_memory_vault_v1';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_keystoreChannel, null);
  });

  testWidgets('016 page adds encrypted memory, changes layer and deletes it',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final encrypted = <String, String>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_keystoreChannel, (call) async {
      final text = call.arguments?['text'] as String? ?? '';
      if (call.method == 'encryptSecret') {
        final blob = 'enc1:${base64Url.encode(utf8.encode(text))}';
        encrypted[blob] = text;
        return blob;
      }
      if (call.method == 'decryptSecret') return encrypted[text];
      return null;
    });
    final store = AppStore();
    await store.load();
    await tester.pumpWidget(MaterialApp(home: MemoryPage(store: store)));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'synthetic vault entry');
    await tester.tap(find.text('记下'));
    await tester.pumpAndSettle();
    expect(find.text('synthetic vault entry'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    final vault = prefs.getString(_memoryVaultKey)!;
    expect(vault, contains('enc1:'));
    expect(vault, isNot(contains('synthetic vault entry')));
    final reloaded = AppStore();
    await reloaded.load();
    expect(reloaded.memories.single.text, 'synthetic vault entry');

    await tester.tap(find.byTooltip('管理记忆'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('事实'));
    await tester.pumpAndSettle();
    expect(store.memories.single.layer, 'fact');

    await tester.tap(find.byTooltip('管理记忆'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(store.memories, isEmpty);
    expect(find.text('synthetic vault entry'), findsNothing);
  });
}
