import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_agent/capsule_import.dart';
import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/p2_capsule.dart';
import 'package:pocket_agent/pages/p2_capabilities_page.dart';
import 'package:pocket_agent/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppStore store;
  const first = {'title': '测试任务', 'status': 'paused', 'nextStep': '继续验证'};
  const second = {'title': '第二条', 'status': 'done'};
  const appearance = {'themeMode': 'dark', 'fontScale': 1.15};
  const fixture = {
    'plans': [first, first, second],
    'appearance': appearance
  };
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    store = AppStore();
    await store.load();
  });

  test('029 exact preview preserves order, status and source after restart',
      () async {
    final preview = CapsuleImportPreview.inspect(fixture, store);
    expect(preview.additions, hasLength(2));
    expect(preview.duplicates, 1);
    expect(preview.summary, contains('115%'));
    expect(store.taskPlans, isEmpty);
    await preview.apply(store);
    await expectLater(preview.apply(store), throwsStateError);
    final reopened = AppStore();
    await reopened.load();
    expect(reopened.taskPlans.map((p) => p.title), ['测试任务', '第二条']);
    expect(reopened.taskPlans.map((p) => p.status), ['paused', 'done']);
    expect(reopened.taskPlans.first.sourceLabel, '来自加密胶囊');
    expect(reopened.taskPlans.first.events.single.type, 'imported');
    expect(reopened.themeMode, 'dark');
    expect(reopened.fontScale, 1.15);
    final retry = CapsuleImportPreview.inspect(fixture, reopened);
    expect(retry.duplicates, 3);
    expect(retry.additions, isEmpty);
    final exported = CapsuleImportPreview.exportState(reopened,
        plans: true, appearance: true);
    expect(jsonEncode(exported), isNot(contains('sourceSessionId')));
    expect(jsonEncode(exported), isNot(contains('events')));
  });

  test('029 malformed, oversized and unknown state never partially applies',
      () {
    for (final state in <Map<String, dynamic>>[
      {},
      {'settings': appearance},
      {'plans': null},
      {
        'plans': [first, null]
      },
      {
        'plans': [
          {'title': ' '}
        ]
      },
      {
        'plans': [
          {'title': 'long' * 26}
        ]
      },
      {
        'plans': [
          {'title': 'title', 'status': 'active!'}
        ]
      },
      {
        'plans': [
          {'title': 'title', 'details': 1}
        ]
      },
      {
        'plans': [
          {'title': 'title', 'token': 'forbidden'}
        ]
      },
      {'plans': List.filled(101, first)},
      {
        'appearance': {'themeMode': 'unsupported', 'fontScale': 1.0}
      },
      {
        'appearance': {'themeMode': 'dark', 'fontScale': 1.5}
      },
      {
        'appearance': {'themeMode': 'light', 'fontScale': double.nan}
      },
    ]) {
      expect(() => CapsuleImportPreview.inspect(state, store),
          throwsFormatException);
    }
    expect(store.taskPlans, isEmpty);
    expect(store.themeMode, 'system');
  });

  test('029 stale target and capacity reject the whole reviewed transaction',
      () async {
    final preview = CapsuleImportPreview.inspect(fixture, store);
    store.themeMode = 'light';
    await expectLater(preview.apply(store), throwsStateError);
    expect(store.taskPlans, isEmpty);
    for (var i = 0; i < 99; i++) {
      store.taskPlans.add(
          TaskPlan(id: 'p$i', title: 'task $i', createdAt: 1, updatedAt: 1));
    }
    expect(() => CapsuleImportPreview.inspect(fixture, store),
        throwsFormatException);
    expect(store.taskPlans, hasLength(99));
    expect(store.themeMode, 'light');
  });

  test('029 storage failure restores the previous state and appearance',
      () async {
    final uninitialized = AppStore();
    final preview = CapsuleImportPreview.inspect(fixture, uninitialized);
    await expectLater(preview.apply(uninitialized), throwsStateError);
    expect(uninitialized.taskPlans, isEmpty);
    expect(uninitialized.themeMode, 'system');
    expect(uninitialized.fontScale, 1.0);
  });

  testWidgets(
      '029 typing after preview invalidates the pending restore until decrypted again',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(430, 1300));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const channel = MethodChannel('pocket_agent/capsule_crypto');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        channel,
        (call) async =>
            jsonEncode({'version': 1, 'createdAt': 1, 'state': fixture}));
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(MaterialApp(home: CapsulePage(store: store)));
    await tester.enterText(find.byType(TextField).first, 'qa-only-12345678');
    await tester.enterText(find.byType(TextField).last,
        '${P2CapsuleCodec.format}${base64Url.encode(utf8.encode('fixture'))}');
    for (final field in [
      find.byType(TextField).first,
      find.byType(TextField).last
    ]) {
      await tester.tap(find.text('解密并预览'));
      await tester.pumpAndSettle();
      expect(find.text('确认恢复到本机'), findsOneWidget);
      expect(find.textContaining('追加 2 条计划'), findsOneWidget);
      await tester.enterText(field, 'changed-field-12345');
      await tester.pumpAndSettle();
      expect(find.text('确认恢复到本机'), findsNothing);
      expect(store.taskPlans, isEmpty);
    }
  });
}
