import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/skydive/dsl.dart';
import 'package:pocket_agent/skydive/safety.dart';
import 'package:pocket_agent/skydive/snapshot.dart';

void main() {
  group('DSL v2 解析', () {
    test('规范 3.6 示例都能解析', () {
      const examples = [
        'tap @n12 ttl=900 at=7 hash="9f2a" expect="搜索页"',
        'type "猫咪" ttl=900 then=ENTER',
        'swipe (540,1600) -> (540,600) dur=260 ttl=900',
        'press @n24 dur=600 ttl=900 at=7 hash="9f2a"',
        'key BACK ttl=900',
        'open "com.example.app" ttl=2000',
        'wait 300',
        'ask "页面出现敏感操作，是否继续？" ttl=8000',
        'done "已完成搜索并进入结果页"',
      ];
      for (final e in examples) {
        final b = DslParser.parse(e);
        expect(b.actions.length, 1, reason: e);
      }
      final tap = DslParser.parse(examples[0]).actions.first;
      expect(tap.verb, 'tap');
      expect(tap.selector!.kind, SelectorKind.node);
      expect(tap.selector!.value, 'n12');
      expect(tap.ttl, 900);
      expect(tap.at, 7);
      expect(tap.hash, '9f2a');
      expect(tap.expect, '搜索页');

      final type = DslParser.parse(examples[1]).actions.first;
      expect(type.text, '猫咪');
      expect(type.then, 'ENTER');

      final sw = DslParser.parse(examples[2]).actions.first;
      expect([sw.fromX, sw.fromY, sw.toX, sw.toY, sw.dur],
          [540, 1600, 540, 600, 260]);

      final press = DslParser.parse(examples[3]).actions.first;
      expect(press.dur, 600);

      final key = DslParser.parse(examples[4]).actions.first;
      expect(key.keyName, 'BACK');

      expect(DslParser.parse(examples[5]).actions.first.text, 'com.example.app');
      expect(DslParser.parse(examples[6]).actions.first.waitMs, 300);
      // wait 上限放宽到 5000ms：模型常见的 wait 1500 / wait 2000 都能解析（此前报 E01 wait 范围 0~1000 ms）
      expect(DslParser.parse('wait 1500').actions.first.waitMs, 1500);
      expect(DslParser.parse('wait 5000').actions.first.waitMs, 5000);
      expect(DslParser.parse('wait 0').actions.first.waitMs, 0);
      expect(DslParser.parse(examples[7]).actions.first.text, '页面出现敏感操作，是否继续？');
      expect(DslParser.parse(examples[8]).actions.first.text, '已完成搜索并进入结果页');
    });

    test('多动作批次：分号在字符串外才生效；转义', () {
      final b = DslParser.parse(
          'tap @n12 ttl=900 at=7 hash="9f2a"; type "猫咪" ttl=900; key ENTER ttl=900');
      expect(b.actions.length, 3);
      expect(b.actions[1].verb, 'type');
      expect(b.actions[2].keyName, 'ENTER');

      final b2 = DslParser.parse(r'type "a;b\"c\\d\ne\tf"');
      expect(b2.actions.length, 1);
      expect(b2.actions.first.text, 'a;b"c\\d\ne\tf');
    });

    test('selector 各类型与 scroll 修饰符', () {
      expect(DslParser.parse('tap #"search_btn"').actions.first.selector!.kind,
          SelectorKind.resource);
      expect(DslParser.parse('tap "搜索"').actions.first.selector!.kind,
          SelectorKind.exactText);
      expect(DslParser.parse(r'tap ~"搜.*索"').actions.first.selector!.kind,
          SelectorKind.regex);
      final c = DslParser.parse('tap (180,230)').actions.first.selector!;
      expect(c.kind, SelectorKind.coords);
      expect(c.x, 180);
      expect(c.y, 230);

      final s = DslParser.parse('scroll @n30 dir=up step=300').actions.first;
      expect(s.dir, 'up');
      expect(s.step, 300);

      final noop = DslParser.parse('noop').actions.first;
      expect(noop.verb, 'noop');
    });

    test('扩展动词 shot / screenshot：无参数，只允许 ttl', () {
      final s = DslParser.parse('shot').actions.first;
      expect(s.verb, 'shot');
      expect(s.selector, isNull);
      expect(s.text, isNull);
      expect(s.effectiveTtl, 3000);

      final s2 = DslParser.parse('shot ttl=2000').actions.first;
      expect(s2.ttl, 2000);
      expect(DslParser.parse('shot ttl=99999').actions.first.ttl, 10000);

      final s3 = DslParser.parse('screenshot ttl=500').actions.first;
      expect(s3.verb, 'screenshot');
      expect(s3.ttl, 500);

      final batch = DslParser.parse('shot ; tap (540,900) ttl=900').actions;
      expect(batch.length, 2);
      expect(batch[0].verb, 'shot');
      expect(batch[1].selector!.kind, SelectorKind.coords);

      for (final bad in [
        'shot @n1', // 不接受选择器
        'shot "abc"', // 不接受文本
        'shot at=1', // 不支持 at
        'shot ttl=abc', // ttl 非整数
        'shotts', // 未知动词
      ]) {
        expect(() => DslParser.parse(bad), throwsA(isA<DslError>()),
            reason: '应当报错：$bad');
      }

      // 截图是只读动作：L0 直接放行
      final d = SafetyEngine.evaluate(s);
      expect(d.level, 'L0');
      expect(d.decision, 'allow');
    });

    test('shot rect=(x1,y1,x2,y2)：局部裁剪区域的解析与校验', () {
      final r = DslParser.parse('shot rect=(100,300,980,1000)').actions.first;
      expect(r.verb, 'shot');
      expect(r.rect, [100, 300, 980, 1000]);
      expect(r.toJson()['rect'], [100, 300, 980, 1000]);

      final r2 =
          DslParser.parse('shot rect=( 10 , 20 , 300 , 400 ) ttl=2000').actions.first;
      expect(r2.rect, [10, 20, 300, 400]);
      expect(r2.ttl, 2000);

      final r3 = DslParser.parse('screenshot rect=(0,0,1080,2400)').actions.first;
      expect(r3.rect, [0, 0, 1080, 2400]);

      // 裁剪只能给 shot 用
      expect(() => DslParser.parse('tap (100,200) rect=(0,0,10,10)'),
          throwsA(isA<DslError>()));

      for (final bad in [
        'shot rect=(600,200,100,400)', // x2 <= x1
        'shot rect=(100,400,600,200)', // y2 <= y1
        'shot rect=(-5,0,100,100)', // 负数
        'shot rect=(100,200,600)', // 少一个数
        'shot rect=100,200,600,400', // 缺括号
        'shot rect=(100,200,600,400', // 缺右括号
        'shot rect=(0,0,99999,100)', // 超出上限
        'shot rect=(0,0,600,400) rect=(0,0,10,10)', // 重复
        'shot rect=(0,0,600,400) ttl=abc',
      ]) {
        expect(() => DslParser.parse(bad), throwsA(isA<DslError>()),
            reason: '应当报错：$bad');
      }
    });

    test('非法输入一律 E01', () {
      final bad = [
        '',
        '   ',
        'jump @n1', // 未知动词
        'tap', // 缺参数
        'tap@n12', // 动词后缺空格
        'tap @n12 ttl=900 ttl=800', // 重复修饰符（不允许后者覆盖）
        'tap @n12 dir=up', // 动词不支持的修饰符
        'tap @n12 ttl=abc', // 非整数
        'key SPACE', // 未知按键
        'wait 5001', // 超过 5000ms 上限
        'type "abc', // 未闭合字符串
        r'type "a\q"', // 不支持的转义
        'tap # comment', // 不支持注释
        'tap @n12;', // 结尾分号
        'tap @n12 ; ; tap @n13', // 空动作
        'tap ~"("', // 非法正则
        'swipe (1,2) (3,4)', // 缺 ->
        'open ""', // 空文本
        'noop now', // noop 带参数
        'tap @n12 hash=""', // 空 hash
        'tap "a" then=ENTER', // tap 不支持 then
      ];
      for (final s in bad) {
        expect(() => DslParser.parse(s), throwsA(isA<DslError>()),
            reason: '应当报错：$s');
      }

      final many = List.generate(11, (i) => 'noop').join('; ');
      expect(() => DslParser.parse(many), throwsA(isA<DslError>()));

      expect(() => DslParser.parse('type "${'a' * 8100}"'),
          throwsA(isA<DslError>()));
      expect(() => DslParser.parse('type "${'a' * 3000}"'),
          throwsA(isA<DslError>()));
    });

    test('ttl 超上限收敛、retry 上限、digest', () {
      final a = DslParser.parse('tap @n1 ttl=99999 retry=9').actions.first;
      expect(a.ttl, 3000);
      expect(a.retry, 3);

      final b = DslParser.parse('tap @n1');
      expect(b.digest, startsWith('sha256:'));
      expect(b.digest.length, 7 + 64);
      expect(b.digest, DslParser.parse('tap @n1').digest);
      expect(b.digest, isNot(DslParser.parse('tap @n2').digest));
    });
  });

  group('流式预解析 + commit', () {
    test('未收到 last 不得提交，digest 不符报 E10，校验通过后返回批次', () {
      final buf = DslStreamBuffer('a1');
      buf.feed('tap @n12 ttl=900 at=7', last: false);
      buf.feed(' hash="9f2a" expect="搜索页"', last: true);
      expect(buf.lastSeen, isTrue);
      expect(buf.preview, isNotNull);

      final full = buf.raw;
      final good = 'sha256:${crypto.sha256.convert(utf8.encode(full))}';

      expect(() => buf.commit('sha256:deadbeef'),
          throwsA(predicate((e) => e is DslError && e.code == 'E10')));
      final batch = buf.commit(good);
      expect(batch.actions.length, 1);
      expect(batch.actions.first.hash, '9f2a');
      expect(buf.committed, isTrue);

      // 已提交后不能再追加/重复提交
      expect(() => buf.feed('tap @n1'), throwsA(isA<DslError>()));
      expect(() => buf.commit(good), throwsA(isA<DslError>()));
    });

    test('片段没给 last=true 时 commit 被拒', () {
      final buf = DslStreamBuffer('a2');
      buf.feed('wait 100');
      expect(() => buf.commit('anything'), throwsA(isA<DslError>()));
    });
  });

  group('Safety Engine', () {
    test('L3（支付/转账/验证码）必须逐次确认，自动同意也绕不过', () {
      for (final s in ['tap "确认支付"', 'tap "转账"', 'tap "获取验证码"']) {
        final a = DslParser.parse(s).actions.first;
        final d = SafetyEngine.evaluate(a, autoApproveAll: true);
        expect(d.level, 'L3', reason: s);
        expect(d.decision, 'require_user', reason: s);
      }
    });

    test('L2（发送/提交/删除）：默认要确认，自动同意可放行', () {
      final a = DslParser.parse('tap "发送"').actions.first;
      final d1 = SafetyEngine.evaluate(a);
      expect(d1.level, 'L2');
      expect(d1.decision, 'require_user');

      final d2 = SafetyEngine.evaluate(a, autoApproveAll: true);
      expect(d2.level, 'L2');
      expect(d2.decision, 'allow');
    });

    test('普通动作 allow、输入是 L1、实际节点文本也会参与判断', () {
      final sw = DslParser.parse('swipe (540,1600) -> (540,600)').actions.first;
      expect(SafetyEngine.evaluate(sw).decision, 'allow');

      final t = DslParser.parse('type "你好"').actions.first;
      final dt = SafetyEngine.evaluate(t);
      expect(dt.level, 'L1');
      expect(dt.decision, 'allow');

      final tap = DslParser.parse('tap @n3').actions.first;
      expect(SafetyEngine.evaluate(tap).decision, 'allow');
      expect(
          SafetyEngine.evaluate(tap, targetText: '确认转账').level, 'L3');
    });
  });

  group('UI 快照（seq / hash / 节点 id）', () {
    Map<String, dynamic> dump() => {
          'ok': true,
          'package': 'com.demo',
          'w': 1080,
          'h': 2400,
          'nodes': [
            {
              'i': 0,
              'text': '搜索',
              'cls': 'Button',
              'rid': 'com.demo:id/search_btn',
              'bounds': [100, 200, 220, 260],
              'clickable': true,
              'enabled': true,
            },
            {
              'i': 1,
              'text': '',
              'desc': '输入框',
              'cls': 'EditText',
              'bounds': [240, 200, 880, 260],
              'editable': true,
            },
          ],
        };

    test('节点 id / rid 匹配 / hash 稳定性', () {
      final s = UiSnapshot.fromDump(dump(), 1);
      expect(s.seq, 1);
      expect(s.nodes.length, 2);
      expect(s.nodes[0].id, 'n0');
      expect(s.nodes[0].cx, 160);
      expect(s.nodes[0].cy, 230);
      expect(s.matchesRid(s.nodes[0], 'search_btn'), isTrue);
      expect(s.matchesRid(s.nodes[0], 'com.demo:id/search_btn'), isTrue);
      expect(s.hash.length, 8);
      expect(s.nodeById('n1')!.desc, '输入框');
      expect(s.promptText(), contains('@n0'));
      expect(s.promptText(), contains('seq=1'));

      // 同样内容 hash 稳定；内容一变 hash 就变（旧快照引用随之作废）
      expect(UiSnapshot.fromDump(dump(), 1).hash, s.hash);
      final d2 = dump();
      ((d2['nodes'] as List)[0] as Map)['text'] = '搜索一下';
      expect(UiSnapshot.fromDump(d2, 1).hash, isNot(s.hash));
    });
  });

  group('长期记忆 remember 动词', () {
    test('带引号的 remember 解析', () {
      final b = DslParser.parse('remember "打欢乐斗地主不要加倍"');
      expect(b.actions.length, 1);
      expect(b.actions.first.verb, 'remember');
      expect(b.actions.first.text, '打欢乐斗地主不要加倍');
    });

    test('不带引号的 remember 到分号截止，可接后续动作', () {
      final b = DslParser.parse('remember 不要点右上角托管 ; done "已记住"');
      expect(b.actions.length, 2);
      expect(b.actions[0].verb, 'remember');
      expect(b.actions[0].text, '不要点右上角托管');
      expect(b.actions[1].verb, 'done');
    });

    test('空记忆与多余修饰符报 E01', () {
      expect(() => DslParser.parse('remember ""'),
          throwsA(isA<DslError>().having((e) => e.code, 'code', 'E01')));
      expect(() => DslParser.parse('remember "abc" ttl=2000'),
          throwsA(isA<DslError>().having((e) => e.code, 'code', 'E01')));
    });
  });

  group('DSL 宽容分隔与整批修饰符兼容', () {
    test('换行分隔多条动作', () {
      final b = DslParser.parse('tap (100,200)\nwait 300\nshot');
      expect(b.actions.length, 3);
      expect(b.actions[0].verb, 'tap');
      expect(b.actions[1].waitMs, 300);
      expect(b.actions[2].verb, 'shot');
    });

    test('分号后换行与独立 ttl 段合并到前一动作', () {
      final b = DslParser.parse('tap (930,710); tap (1030,710) ; ttl=2000\nshot');
      expect(b.actions.length, 3);
      expect(b.actions[1].ttl, 2000);
      expect(b.actions[2].verb, 'shot');
      // 修饰符用到了当前动作不支持的键时仍按规格报错
      expect(() => DslParser.parse('shot ; dir=up'), throwsA(isA<DslError>()));
    });

    test('末尾分号仍然报错（规格保持）', () {
      expect(() => DslParser.parse('tap (100,200);'), throwsA(isA<DslError>()));
    });
  });

  group('ddz 斗地主动词解析', () {
    test('解析带竖线和空格的参数字符串及 ttl 修饰符', () {
      final b = DslParser.parse(
          'ddz "hand=大王 2 2 A K|last=K K|role=farmer|fx=600|lx=1400" ttl=8000');
      expect(b.actions.length, 1);
      expect(b.actions.first.verb, 'ddz');
      expect(b.actions.first.text, contains('hand=大王 2 2 A K'));
    });

    test('ddz 可与其他动作成批且换行分隔，空参报错', () {
      final b = DslParser.parse('ddz "mode=bid|hand=2 2 A K"\nshot');
      expect(b.actions.length, 2);
      expect(b.actions[1].verb, 'shot');
      expect(() => DslParser.parse('ddz ""'), throwsA(isA<DslError>()));
    });
  });


  group('DSML 野生格式健壮转换', () {
    test('紧凑标准 DSML 标签可转为 open/tap/key', () {
      final s = tryConvertDsmlScript(
          '<|DSML|calls><|DSML|invoke name="open"><|DSML|parameter name="package" string="true">com.qqgame.hlddz</|DSML|parameter></|DSML|invoke><|DSML|invoke name="key"><|DSML|parameter name="key">BACK</|DSML|parameter></|DSML|invoke></|DSML|calls>');
      expect(s, isNotNull);
      final b = DslParser.parse(s!);
      expect(b.actions[0].verb, 'open');
      expect(b.actions[0].text, 'com.qqgame.hlddz');
      expect(b.actions[1].keyName, 'BACK');
    });

    test('管道符带空格的野生标签 + 参数写在 name 里也能转', () {
      const raw =
          '< | | DSML | | calls>\n< | | DSML | | invoke name="tap (540,1600)"></ | | DSML | | parameter>\n</ | | DSML | | invoke>\n</ | | DSML | | calls>';
      final s = tryConvertDsmlScript(raw);
      expect(s, isNotNull);
      final b = DslParser.parse(s!);
      expect(b.actions.length, 1);
      expect(b.actions.first.verb, 'tap');
    });

    test('参数裸写在 body 无标签包裹（phone_open_app / phone_tap）', () {
      final s = tryConvertDsmlScript(
          '<|DSML|invoke name="phone_open_app">com.qqgame.hlddz</|DSML|invoke>');
      expect(s, isNotNull);
      expect(DslParser.parse(s!).actions.first.text, 'com.qqgame.hlddz');
    });

    test('ddz 参数从 DSML parameter 重组为合法 ddz 字符串', () {
      final s = tryConvertDsmlScript(
          '<|DSML|invoke name="doudizhu_hint"><|DSML|parameter name="hand">大王 2 2 A K</|DSML|parameter><|DSML|parameter name="last">free</|DSML|parameter></|DSML|invoke>');
      expect(s, isNotNull);
      final b = DslParser.parse(s!);
      expect(b.actions.first.verb, 'ddz');
      expect(b.actions.first.text, contains('hand=大王 2 2 A K'));
      expect(b.actions.first.text, contains('last=free'));
    });
  });
}
