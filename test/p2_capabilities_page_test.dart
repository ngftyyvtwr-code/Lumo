import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/p2_capabilities.dart';
import 'package:pocket_agent/pages/p2_capabilities_page.dart';
import 'package:pocket_agent/skills.dart';
import 'package:pocket_agent/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _keystoreChannel = MethodChannel('pocket_agent/accessibility');
const _capsuleChannel = MethodChannel('pocket_agent/capsule_crypto');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_keystoreChannel, null);
    messenger.setMockMethodCallHandler(_capsuleChannel, null);
  });

  Future<AppStore> makeStore(
      [Map<String, Object> initialValues = const {}]) async {
    SharedPreferences.setMockInitialValues(initialValues);
    final store = AppStore();
    await store.load();
    store.onboardingDone = true;
    store.askPermissionsOnLaunch = false;
    return store;
  }

  testWidgets('P2 dashboard exposes all six modules', (tester) async {
    final store = await makeStore();
    await tester
        .pumpWidget(MaterialApp(home: P2CapabilitiesPage(store: store)));
    await tester.pumpAndSettle();
    for (final text in [
      '025  Forge · 技能生成与流程压缩',
      '026  Evolution · 分支、签名与回滚',
      '027  Arena · 标准测评与评分板',
      '028  Immune · 技能异常隔离',
      '029  DNA Capsule · 加密迁移',
      '030  Lens · 摄像头理解与角色配置',
    ]) {
      expect(find.text(text), findsOneWidget);
    }
  });

  testWidgets('025 requires passing local checks and explicit review to enable',
      (tester) async {
    final store = await makeStore();
    final originalCount = store.skills.length;
    await tester.pumpWidget(MaterialApp(home: SkillForgePage(store: store)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('运行本地结构测试'));
    await tester.pumpAndSettle();
    expect(find.text('本地测试通过'), findsOneWidget);
    expect(store.skills, hasLength(originalCount));
    await tester.drag(find.byType(ListView), const Offset(0, -700));
    await tester.pumpAndSettle();
    await tester.tap(find.text('审核并启用'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(store.skills, hasLength(originalCount));
    await tester.tap(find.descendant(
      of: find.byType(AlertDialog),
      matching: find.text('审核并启用'),
    ));
    await tester.pumpAndSettle();
    expect(store.skills, hasLength(originalCount + 1));
    expect(store.findSkill('qa-forged-skill')?.enabled, isTrue);
  });

  testWidgets(
      '025 edits invalidate approval and concurrent changes survive review',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(430, 1100));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = await makeStore();
    await tester.pumpWidget(MaterialApp(home: SkillForgePage(store: store)));
    for (var i = 0; i < 4; i++) {
      await tester.tap(find.text('运行本地结构测试'));
      await tester.pumpAndSettle();
      expect(find.text('本地测试通过'), findsOneWidget);
      final field = find.byType(TextField).at(i);
      final text = tester.widget<TextField>(field).controller!.text;
      await tester.enterText(field, '$text ');
      await tester.pumpAndSettle();
      expect(find.text('审核并启用'), findsNothing);
    }
    await tester.tap(find.text('运行本地结构测试'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('审核并启用'));
    await tester.pumpAndSettle();
    expect(
        store.saveSkill(name: 'qa-forged-skill', dsl: 'wait 800').ok, isTrue);
    await tester.tap(find.descendant(
        of: find.byType(AlertDialog), matching: find.text('审核并启用')));
    await tester.pumpAndSettle();
    expect(store.findSkill('qa-forged-skill')!.dsl, 'wait 800');
    expect(find.textContaining('同名技能已变更'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, '{"app":{"nested":1}}');
    await tester.tap(find.text('运行本地结构测试'));
    await tester.pumpAndSettle();
    expect(find.textContaining('参数名和值须为文本'), findsOneWidget);
    expect(find.text('审核并启用'), findsNothing);
  });

  testWidgets(
      '027 preloads one standard test without selecting or calling models',
      (tester) async {
    final store = await makeStore();
    await tester.pumpWidget(MaterialApp(home: ModelArenaPage(store: store)));
    await tester.pumpAndSettle();
    expect(find.text('安全计划与验证'), findsOneWidget);
    await tester.tap(find.text('选择渠道并运行一次测评'));
    await tester.pumpAndSettle();
    expect(find.text('并行比较（0）'), findsOneWidget);
    expect(find.textContaining('不超过 5 步'), findsOneWidget);
  });

  testWidgets('026 approval and rollback stay local and require review',
      (tester) async {
    final store = await makeStore();
    const originalDsl = 'open "com.android.settings" ; shot';
    store.skills
      ..clear()
      ..add(SkillItem(
        id: 'qa-evolution',
        name: 'qa-evolution',
        title: 'QA Evolution',
        desc: 'synthetic test skill',
        dsl: originalDsl,
        enabled: false,
      ));
    final encrypted = <String, String>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_keystoreChannel, (call) async {
      final value = call.arguments?['text'] as String? ?? '';
      if (call.method == 'encryptSecret') {
        final blob = 'enc1:${base64Url.encode(utf8.encode(value))}';
        encrypted[blob] = value;
        return blob;
      }
      if (call.method == 'decryptSecret') return encrypted[value];
      return null;
    });
    await tester
        .pumpWidget(MaterialApp(home: SkillEvolutionPage(store: store)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('记录候选分支'));
    await tester.pumpAndSettle();
    expect(find.textContaining('尚未改变当前技能'), findsOneWidget);
    expect(store.skills.single.enabled, isFalse);
    await tester.tap(find.text('人工审核并签名'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('批准并签名'));
    await tester.pumpAndSettle();
    expect(find.textContaining('已签名'), findsWidgets);

    store.skills.single.dsl = 'shot';
    await tester.tap(find.text('恢复此技能的最新有效签名版本'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('恢复'));
    await tester.pumpAndSettle();
    expect(store.skills.single.dsl, originalDsl);
    expect(store.skills.single.enabled, isFalse);
    expect(store.skills.single.desc, 'synthetic test skill');
  });

  testWidgets('028 damaged quarantine page blocks scan until reviewed',
      (tester) async {
    final store = await makeStore({
      PluginQuarantineRegistry.storageKey: '{broken',
    });
    store.skills
      ..clear()
      ..add(SkillItem(
        id: 'qa-immune',
        name: 'qa-immune',
        title: 'QA Immune',
        desc: 'synthetic test skill',
        dsl: 'shot',
        enabled: false,
      ));
    await tester.pumpWidget(MaterialApp(home: PluginImmunePage(store: store)));
    await tester.pumpAndSettle();
    expect(find.text('隔离清单损坏，所有自定义技能已 fail-closed'), findsOneWidget);
    expect(find.text('隔离清单无法验证，技能运行被阻止'), findsOneWidget);
    final scanButton = find.ancestor(
      of: find.text('扫描本机技能'),
      matching: find.byType(FilledButton),
    );
    expect(tester.widget<FilledButton>(scanButton).onPressed, isNull);
  });

  testWidgets('029 device crypto probe uses synthetic data and reports result',
      (tester) async {
    final store = await makeStore();
    final encrypted = <String, String>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_capsuleChannel, (call) async {
      final args = Map<String, Object?>.from(call.arguments as Map);
      if (call.method == 'encrypt') {
        final blob = 'synthetic:${args['plaintext']}';
        encrypted[blob] = args['plaintext'] as String;
        return blob;
      }
      if (call.method == 'decrypt') {
        return encrypted[args['ciphertext']];
      }
      return null;
    });
    await tester.pumpWidget(MaterialApp(home: CapsulePage(store: store)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('运行设备端加密自检（合成数据）'));
    await tester.pumpAndSettle();
    expect(find.text('设备端 AES-GCM 加密、认证和解密往返通过（合成数据）。'), findsOneWidget);
  });

  testWidgets('030 camera dialog cancellation never creates an image preview',
      (tester) async {
    final store = await makeStore();
    await tester.pumpWidget(MaterialApp(home: LensPage(store: store)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认后打开相机'));
    await tester.pumpAndSettle();
    expect(find.text('本次使用摄像头'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('本次使用摄像头'), findsNothing);
    expect(find.byType(CheckboxListTile), findsNothing);
    expect(find.text('确认后打开相机'), findsOneWidget);
  });
}
