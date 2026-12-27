import 'package:flutter_test/flutter_test.dart';

import 'package:pocket_agent/skills.dart';
import 'package:pocket_agent/skydive/dsl.dart';
import 'package:pocket_agent/skydive/executor.dart';
import 'package:pocket_agent/skydive/safety.dart';
import 'package:pocket_agent/tools.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    SafetyEngine.extraBlockedPkgs.clear();
    SafetyEngine.guardPaymentApps = true;
  });

  group('技能宏模型与渲染', () {
    test('parseSkillSpec 解析竖线分隔的参数并允许 | 与逗号', () {
      final p = parseSkillSpec('open-app-shot|app=com.tencent.mm|wait_ms=1200');
      expect(p.name, 'open-app-shot');
      expect(p.args['app'], 'com.tencent.mm');
      expect(p.args['wait_ms'], '1200');

      expect(() => parseSkillSpec('  '), throwsA(isA<FormatException>()));
      expect(() => parseSkillSpec('demo|noEquals'),
          throwsA(isA<FormatException>()));
    });

    test('renderSkillBatch 默认值、覆盖、引号转义与未知参数拦截', () {
      final sk = SkillItem(
        id: 's1',
        name: 'test-type',
        title: '输入测试',
        desc: '',
        dsl: 'type "{{word}}" ttl=1000 ; noop',
        params: const {'word': '默认文本'},
      );
      final b1 = renderSkillBatch(sk, const {});
      expect(b1.actions.length, 2);
      expect(b1.actions.first.text, '默认文本');

      final b2 = renderSkillBatch(sk, {'word': '含"引号"文本'});
      expect(b2.actions.first.text, '含"引号"文本');

      final list = buildDefaultSkills();
      final b3 = renderSkillBatch(
          list.first, parseSkillSpec('open-app-shot|app=com.example.game').args);
      expect(b3.actions.first.text, 'com.example.game');
    });

    test('renderSkillBatch 拒绝嵌套 skill、未知占位与超 10 步', () {
      final nested = SkillItem(
          id: 'n1', name: 'a', title: 'a', desc: '', dsl: 'skill "other"');
      expect(() => renderSkillBatch(nested, const {}),
          throwsA(isA<FormatException>()));

      final unknownPh = SkillItem(
          id: 'n2', name: 'b', title: 'b', desc: '', dsl: 'open {{missing}}');
      expect(() => renderSkillBatch(unknownPh, const {}),
          throwsA(isA<FormatException>()));

      final tooLong = SkillItem(
        id: 'n3',
        name: 'c',
        title: 'c',
        desc: '',
        dsl: List.filled(11, 'noop').join(' ; '),
      );
      expect(() => renderSkillBatch(tooLong, const {}),
          throwsA(isA<FormatException>()));
    });

    test('validateSkillDefinition 检查必填默认参数与技能名', () {
      expect(
          validateSkillDefinition(
              name: 'ok-name',
              dsl: 'open "{{app}}"',
              params: const {'app': 'a.b'}),
          isNull);
      expect(
          validateSkillDefinition(
              name: 'ok-name', dsl: 'open "{{app}}"', params: const {}),
          isNotNull);
      expect(validateSkillDefinition(name: 'bad|name', dsl: 'noop', params: const {}), isNotNull);
    });
  });

  group('普通工具安全闸与名单护栏', () {
    test('坐标点击高危文字即使开了全自动也必须人工确认(L3)', () {
      final d = SafetyEngine.evaluateToolCall(
        'phone_tap',
        const {'x': 100, 'y': 200},
        targetText: '确认支付 ¥100',
        autoApproveAll: true,
      );
      expect(d.isRequireUser, isTrue);
      expect(d.level, 'L3');

      final safe = SafetyEngine.evaluateToolCall(
        'phone_tap',
        const {'x': 100, 'y': 200},
        targetText: '设置',
        autoApproveAll: true,
      );
      expect(safe.isAllow, isTrue);
    });

    test('不碰名单优先于一切自动允许', () {
      SafetyEngine.extraBlockedPkgs.add('com.secret.app');
      final d = SafetyEngine.evaluateToolCall(
        'phone_open_app',
        const {'app': 'com.secret.app'},
        autoApproveAll: true,
      );
      expect(d.isBlock, isTrue);
    });

    test('支付类应用内普通点击受保护，系统返回键可放行', () {
      final tap = SafetyEngine.evaluateToolCall(
        'phone_tap',
        const {'x': 1, 'y': 2},
        pkg: 'com.eg.android.AlipayGphone',
        autoApproveAll: false,
      );
      expect(tap.isAllow, isFalse);

      final back = SafetyEngine.evaluateToolCall(
        'phone_global',
        const {'action': 'back'},
        pkg: 'com.eg.android.AlipayGphone',
        autoApproveAll: false,
      );
      expect(back.isBlock, isFalse);
      expect(SafetyEngine.isPaymentOrBankPkg('com.android.settings'), isFalse);
    });
  });

  group('DSL skill 动词与执行器集成', () {
    test('DslParser 能解析 skill 动词（引号参数与裸技能名）', () {
      final b1 = DslParser.parse('skill "open-app-shot|app=com.android.settings" ttl=8000');
      expect(b1.actions.length, 1);
      expect(b1.actions.first.verb, 'skill');
      expect(b1.actions.first.text, 'open-app-shot|app=com.android.settings');

      final b2 = DslParser.parse('skill open-app-shot');
      expect(b2.actions.first.verb, 'skill');
      expect(b2.actions.first.text, 'open-app-shot');
    });

    test('DslExecutor 执行 skill 回调并透传最后一张截图到回执 detail', () async {
      var called = 0;
      final exec = DslExecutor(
        runSkill: (name, args) async {
          called++;
          expect(name, 'demo');
          expect(args['app'], 'com.example');
          return {
            'ok': true,
            'done': 2,
            'total': 2,
            'summary': '技能 demo 跑完 2 步',
            'last_shot': '/data/local/tmp/shot_demo.png',
            'w': 1080,
            'h': 2400,
          };
        },
      );
      final res = await exec.submit(
          DslParser.parse('skill "demo|app=com.example"'));
      expect(called, 1);
      expect(res.acks.length, 1);
      expect(res.acks.first.isOk, isTrue);
      expect(res.acks.first.detail['shot'], '/data/local/tmp/shot_demo.png');
      expect(res.receipt, contains('技能 demo 跑完 2 步'));
    });

    test('DslExecutor shouldStop 在批次中途生效并返回 E11，不继续执行后续动作', () async {
      var stopFlag = false;
      final exec = DslExecutor(
        shouldStop: () => stopFlag,
        runSkill: (name, args) async {
          stopFlag = true;
          return {'ok': true, 'summary': '第一步完成', 'done': 1, 'total': 1};
        },
      );
      final res = await exec.submit(
          DslParser.parse('skill "first" ; noop ; noop'));
      expect(res.acks.length, 2);
      expect(res.acks.first.isOk, isTrue);
      expect(res.acks.last.code, 'E11');
      expect(res.acks.last.result, 'cancelled');
    });

    test('runTool 的 skill_save 分支在未接 store 时给出明确错误而不崩溃', () async {
      final r = await runTool('skill_save', '{"name":"x","dsl":"noop"}');
      expect(r, contains('ok'));
      expect(r, contains('false'));
    });
  });
}
