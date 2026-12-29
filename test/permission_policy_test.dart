import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/permission_policy.dart';
import 'package:pocket_agent/skydive/dsl.dart';
import 'package:pocket_agent/skydive/executor.dart';
import 'package:pocket_agent/skydive/snapshot.dart';

void main() {
  group('PermissionPolicy.decide', () {
    test('工作区内修改（默认）+ 敏感确认：L0/L1 放行，L2 询问，L3 强制询问', () {
      const p = PermissionPolicy();
      expect(p.mode, permWorkspace);
      expect(
          p.decide(
              level: 'L1',
              safetyAllowed: true,
              isPhone: true,
              readOnlyAction: false),
          decisionAllow);
      expect(
          p.decide(
              level: 'L2',
              safetyAllowed: false,
              isPhone: true,
              readOnlyAction: false),
          decisionAsk);
      expect(
          p.decide(
              level: 'L3',
              safetyAllowed: false,
              isPhone: true,
              readOnlyAction: false),
          decisionAsk);
    });

    test('仅可查看：只读动作放行，其余直接拒绝', () {
      const p = PermissionPolicy(mode: permReadonly);
      expect(
          p.decide(
              level: 'L0',
              safetyAllowed: true,
              isPhone: false,
              readOnlyAction: true),
          decisionAllow);
      expect(
          p.decide(
              level: 'L0',
              safetyAllowed: true,
              isPhone: true,
              readOnlyAction: false),
          decisionDeny);
      expect(
          p.decide(
              level: 'L1',
              safetyAllowed: true,
              isPhone: false,
              readOnlyAction: false),
          decisionDeny);
    });

    test('完全权限：L0/L1/L2 自动放行，L3 仍然强制确认', () {
      const p = PermissionPolicy(mode: permFull);
      expect(p.autoApproveAllTools, isTrue);
      expect(
          p.decide(
              level: 'L2',
              safetyAllowed: false,
              isPhone: true,
              readOnlyAction: false),
          decisionAllow);
      expect(
          p.decide(
              level: 'L3',
              safetyAllowed: false,
              isPhone: true,
              readOnlyAction: false),
          decisionAsk);
    });

    test('手机操控确认=始终免确认：手机类 L2 自动放行，L3 仍确认', () {
      const p = PermissionPolicy(phoneConfirm: phoneConfirmAlways);
      expect(
          p.decide(
              level: 'L2',
              safetyAllowed: false,
              isPhone: true,
              readOnlyAction: false),
          decisionAllow);
      expect(
          p.decide(
              level: 'L3',
              safetyAllowed: false,
              isPhone: true,
              readOnlyAction: false),
          decisionAsk);
      // 非手机工具 L2 不受影响
      expect(
          p.decide(
              level: 'L2',
              safetyAllowed: false,
              isPhone: false,
              readOnlyAction: false),
          decisionAsk);
      expect(p.canAllowForTurn(level: 'L2', isPhone: true), isTrue);
    });

    test('手机操控确认=每次都确认：手机类 L0/L1 也询问，只读工具不询问', () {
      const p = PermissionPolicy(phoneConfirm: phoneConfirmEvery);
      expect(
          p.decide(
              level: 'L0',
              safetyAllowed: true,
              isPhone: true,
              readOnlyAction: false),
          decisionAsk);
      expect(
          p.decide(
              level: 'L0',
              safetyAllowed: true,
              isPhone: false,
              readOnlyAction: true),
          decisionAllow);
      expect(p.canAllowForTurn(level: 'L1', isPhone: true), isFalse);
      expect(p.canAllowForTurn(level: 'L3', isPhone: true), isFalse);
    });

    test('非法值回落到默认档位', () {
      const p = PermissionPolicy(mode: 'xxx', phoneConfirm: 'yyy');
      expect(p.mode, permWorkspace);
      expect(p.phoneConfirm, phoneConfirmSensitive);
      expect(normalizePermMode(null), permWorkspace);
    });

    test('工具分类', () {
      expect(isPhoneControlTool('phone_tap'), isTrue);
      expect(isPhoneControlTool('phone_screen'), isFalse);
      expect(isReadOnlyTool('get_current_time'), isTrue);
      expect(isReadOnlyTool('phone_tap'), isFalse);
      expect(isMutatingDslVerb('tap'), isTrue);
      expect(isMutatingDslVerb('shot'), isFalse);
    });

    test('仅可查看档拒绝记忆和技能的持久化修改', () {
      const policy = PermissionPolicy(mode: permReadonly);
      for (final name in <String>[
        'memory_save',
        'memory_forget',
        'skill_save',
        'skill_run',
      ]) {
        final readOnlyAction = isReadOnlyTool(name);
        expect(readOnlyAction, isFalse, reason: '$name mutates local state');
        expect(
          policy.decide(
            level: 'L0',
            safetyAllowed: true,
            isPhone: false,
            readOnlyAction: readOnlyAction,
          ),
          decisionDeny,
          reason: '$name must be denied in read-only mode',
        );
      }
      expect(isReadOnlyTool('skill_list'), isTrue);
      expect(permDesc(permReadonly), contains('不执行手机操作'));
      expect(permDesc(permReadonly), contains('不保存或删除记忆/技能'));
    });
  });

  group('对话预设', () {
    test('6 个预设齐全，顺序与标题正确', () {
      expect(chatPresets.map((e) => e.id).toList(), <String>[
        presetStandard,
        presetChat,
        presetPtc,
        presetMinimal,
        presetCreative,
        presetCompanion,
      ]);
      expect(presetTitle(presetStandard), '标准模式');
      expect(presetTitle(presetPtc), 'PTC 模式');
      expect(presetTitle(presetMinimal), '极简模式');
      expect(presetTitle(presetCreative), '创造模式');
      expect(presetTitle(presetCompanion), '伙伴');
    });

    test('chat / 伙伴不挂工具，其余预设挂工具', () {
      expect(presetUsesTools(presetChat), isFalse);
      expect(presetUsesTools(presetCompanion), isFalse);
      expect(presetUsesTools(presetStandard), isTrue);
      expect(presetUsesTools(presetPtc), isTrue);
      expect(presetUsesTools(presetMinimal), isTrue);
      expect(presetUsesTools(presetCreative), isTrue);
    });

    test('未知预设回落到标准模式，提示词附加块正确', () {
      expect(presetById('nope').id, presetStandard);
      expect(presetPromptAddon(presetPtc), contains('PTC'));
      expect(presetPromptAddon(presetMinimal), contains('极简'));
      expect(presetPromptAddon(presetCreative), contains('skill_save'));
      expect(presetPromptAddon(presetCompanion), contains('伙伴'));
      expect(presetPromptAddon(presetStandard), isNull);
    });
  });

  group('DslExecutor 接入权限策略', () {
    test('仅可查看档：open 动作直接 E12 拒绝，不弹确认也不执行', () async {
      var asked = 0;
      const p = PermissionPolicy(mode: permReadonly);
      final exec = DslExecutor(
        policyDecide: (verb, isPhone, ro, level, safetyAllowed) => p.decide(
          level: level,
          safetyAllowed: safetyAllowed,
          isPhone: isPhone,
          readOnlyAction: ro,
        ),
        confirm: (a, s) async {
          asked++;
          return true;
        },
      );
      exec.debugSetSnapshot(UiSnapshot.fromDump({
        'package': 'com.android.launcher',
        'w': 1080,
        'h': 2400,
        'nodes': []
      }, 1));
      final res = await exec.submit(DslParser.parse('open "com.example.app"'));
      expect(res.acks.length, 1);
      expect(res.acks.first.code, 'E12');
      expect(res.acks.first.detail['error'].toString(), contains('仅可查看'));
      expect(asked, 0);
    });

    test('未接策略回调时执行器保持原行为（沿用安全引擎默认判定）', () async {
      final exec = DslExecutor();
      final res = await exec.submit(DslParser.parse('noop'));
      expect(res.acks.first.isOk, isTrue);
    });
  });
}
