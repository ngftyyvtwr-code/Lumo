import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/skydive/doudizhu_ai.dart';

void main() {
  group('斗地主牌型解析与判定', () {
    test('解析中文王/花色/10/紧凑串并降序排列', () {
      expect(parseDdzCards('大王 小王 2 2 A K Q J 10 9'),
          [18, 17, 16, 16, 14, 13, 12, 11, 10, 9]);
      expect(parseDdzCards('2♠2♥AA'), [16, 16, 14, 14]);
      expect(parseDdzCards('101099'), [10, 10, 9, 9]);
    });

    test('基本牌型与压制规则', () {
      final s = identifyDdzCombo(parseDdzCards('3 4 5 6 7'));
      expect(s, isNotNull);
      expect(s!.type, 'straight');
      expect(s.main, 7);
      final sLonger = identifyDdzCombo(parseDdzCards('4 5 6 7 8'));
      expect(sLonger!.beats(s), isTrue); // 同长（5张）4~8 压 3~7
      expect(s.beats(sLonger), isFalse);

      final straight6 = identifyDdzCombo(parseDdzCards('3 4 5 6 7 8'));
      expect(s.beats(straight6), isFalse); // 长度不同的顺子不能压

      final pairA = identifyDdzCombo(parseDdzCards('A A'))!;
      final pair2 = identifyDdzCombo(parseDdzCards('2 2'))!;
      expect(pair2.beats(pairA), isTrue);
      expect(pairA.beats(pair2), isFalse);

      final bomb3 = identifyDdzCombo(parseDdzCards('3 3 3 3'))!;
      final rocket = identifyDdzCombo(parseDdzCards('大王 小王'))!;
      expect(bomb3.beats(pair2), isTrue); // 炸弹管对子
      expect(pair2.beats(bomb3), isFalse);
      expect(rocket.beats(bomb3), isTrue); // 王炸最大

      final plane1 = identifyDdzCombo(parseDdzCards('3 3 3 4 4 4 5 6'))!;
      expect(plane1.type, 'plane1');
      expect(plane1.chainLen, 2);
      final plane2 = identifyDdzCombo(parseDdzCards('3 3 3 4 4 4 5 5 6 6'))!;
      expect(plane2.type, 'plane2');
    });

    test('顺子/连对不包含 2 和王', () {
      final hand = parseDdzCards('J Q K A 2 大王');
      final plays = generateDdzPlays(hand, null);
      expect(plays.where((c) => c.type == 'straight'), isEmpty);
    });
  });

  group('斗地主战术决策（有思路）', () {
    test('一把能出完整牌型直接走', () {
      final d = decideDdz(DdzInput(
        hand: parseDdzCards('K K'),
        target: identifyDdzCombo(parseDdzCards('Q Q')),
        isLandlord: true,
        landlordLeft: 2,
        mateLeft: 17,
      ));
      expect(d.pass, isFalse);
      expect(d.handsAfter, 0);
    });

    test('自由出牌优先甩整顺而不是拆散顺子', () {
      // 3 4 5 6 7 顺子 + 对 9 + 单 K → 先出顺子可一手甩 5 张
      final d = decideDdz(DdzInput(
        hand: parseDdzCards('3 4 5 6 7 9 9 K'),
        target: null,
        isLandlord: false,
        landlordLeft: 15,
        mateLeft: 15,
      ));
      expect(d.pass, isFalse);
      expect(d.combo!.type, 'straight');
      expect(d.reason, contains('顺子'));
    });

    test('手牌散且只能用王管普通大牌时保留王不出', () {
      // 手里 12 张散牌、没有 2，只能用王管一张 K → 不出，王留着关键回合
      final d = decideDdz(DdzInput(
        hand: parseDdzCards('大王 小王 3 4 5 6 8 9 10 J Q 5'),
        target: identifyDdzCombo(parseDdzCards('K'))!,
        isLandlord: false,
        landlordLeft: 15,
        mateLeft: 15,
      ));
      expect(d.pass, isTrue);
    });

    test('农民不顶队友出的好牌（牌权让队友）', () {
      final d = decideDdz(DdzInput(
        hand: parseDdzCards('2 A A K 9 8'),
        target: identifyDdzCombo(parseDdzCards('K'))!,
        isLandlord: false,
        landlordLeft: 5,
        mateLeft: 8,
        lastFrom: 'mate',
      ));
      expect(d.pass, isTrue);
      expect(d.reason, contains('队友'));
    });

    test('地主报单（剩1张）优先出对子防单牌逃跑', () {
      final d = decideDdz(DdzInput(
        hand: parseDdzCards('K K 5 6 9'),
        target: null,
        isLandlord: false,
        landlordLeft: 1,
        mateLeft: 12,
      ));
      expect(d.pass, isFalse);
      expect(d.combo!.type, 'pair');
    });

    test('危急拦截对手报单（剩1张且对手出一手小牌能管则管）', () {
      final d = decideDdz(DdzInput(
        hand: parseDdzCards('A 8 5 3'),
        target: identifyDdzCombo(parseDdzCards('K'))!,
        isLandlord: false,
        landlordLeft: 1, // 地主报单，刚出了一张 K
        mateLeft: 10,
        lastFrom: 'opp',
      ));
      expect(d.pass, isFalse);
      expect(d.cards, [14]); // 用 A 压 K（大王小王不在手里，A 刚好够）
    });

    test('叫地主评估：王炸强牌果断抢，散牌弱牌不抢', () {
      final strong = runDdzHint('mode=bid|hand=大王 小王 2 2 A A K 8 8 5');
      expect(strong['bid'], 'grab');
      final weak = runDdzHint('mode=bid|hand=7 5 4 3 8 9 J Q 5 6');
      expect(weak['bid'], 'no_grab');
    });

    test('手牌重叠坐标计算：同点数两张对应两个不同牌位', () {
      final hand = parseDdzCards('大王 2 2 A 3');
      final xs = computeCardTapXs(
        handDesc: hand,
        toPlay: [16, 16],
        firstX: 600,
        lastX: 1400,
      );
      expect(xs.length, 2);
      expect(xs[0], closeTo(800, 1)); // step=(1400-600)/4=200，第 1 张 2 在 index=1 → 800
      expect(xs[1], closeTo(1000, 1)); // 第 2 张 2 在 index=2 → 1000
    });
  });


  test('runDdzHint 返回的 cards_int 是 List<int> 且支持 force=pass', () {
    final r = runDdzHint('hand=2 A K 9 9|last=free|role=farmer|lz=15|mate=15|fx=600|lx=1400|play=1568,595');
    expect(r['ok'], isTrue);
    expect(r['cards'], isA<String>());
    expect(r['cards_int'], isA<List<int>>());
    if (r['action'] == 'play') {
      expect((r['cards_int'] as List<int>).isNotEmpty, isTrue);
      expect(r['tap_coords'], isNotNull);
    }
    final fp = runDdzHint('hand=2 A K 9 9|force=pass|pass=832,595');
    expect(fp['ok'], isTrue);
    expect(fp['action'], 'pass');
    expect(fp['cards_int'], isA<List<int>>());
  });


  test('王炸不在自由出牌或非危急压牌时被拆单出', () {
    final hand = parseDdzCards('大王 小王 2 2 A K K J J 6 5 5 5 5 4 4');
    final free = decideDdz(DdzInput(hand: hand, target: null, isLandlord: true, landlordLeft: hand.length, mateLeft: 15));
    expect(free.pass, isFalse);
    // 自由出牌绝不能拆双王出单王，也不能拆四炸 5
    expect(free.cards.contains(17) || free.cards.contains(18), isFalse);
    final fivesUsed = free.cards.where((x) => x == 5).length;
    expect(fivesUsed == 0 || fivesUsed == 4, isTrue);

    final target2 = identifyDdzCombo(parseDdzCards('2'))!;
    final resp = decideDdz(DdzInput(hand: hand, target: target2, isLandlord: true, landlordLeft: 15, mateLeft: 12));
    if (!resp.pass) {
      // 若选择出牌，绝不能是拆王单出单王（要么是王炸，要么不带王）
      final ju = resp.cards.where((x) => x == 17 || x == 18).length;
      expect(ju == 0 || ju == 2, isTrue);
    }
  });

  test('拆对子凑最小单张被抑制（3 3 9 应出对子 3 3）', () {
    final d = decideDdz(DdzInput(hand: [3, 3, 9], target: null, isLandlord: false, landlordLeft: 12, mateLeft: 14));
    expect(d.pass, isFalse);
    expect(d.combo?.type, 'pair');
    expect(d.cards, [3, 3]);
  });

  test('ddzAutoTapTargetKey 防误点：不抢绝不点 btn、加倍阶段只点 nd', () {
    final weak = runDdzHint('mode=bid|hand=3 5 7 8 9 10 J Q K 3 4 6 9');
    expect(weak['ok'], isTrue);
    final bidVal = weak['bid'].toString();
    final bothM = <String, String>{'btn': '960,595', 'btn_no': '1440,595'};
    if (bidVal == 'grab') {
      expect(ddzAutoTapTargetKey(weak, bothM), 'btn');
    } else {
      expect(ddzAutoTapTargetKey(weak, bothM), 'btn_no');
      // 只传 btn 不传 btn_no 时，no_grab 绝不能选中 btn，必须返回 null 不点
      expect(ddzAutoTapTargetKey(weak, {'btn': '960,595'}), isNull);
    }

    final dbl = runDdzHint('mode=bid|stage=double|hand=大王 小王 2 2 2|btn=763,595');
    expect(dbl['mode'], 'double');
    expect(dbl['action'], 'no_double');
    expect(ddzAutoTapTargetKey(dbl, {'btn': '763,595'}), isNull);
    expect(ddzAutoTapTargetKey(dbl, {'btn': '763,595', 'nd': '1635,595'}), 'nd');
  });
}
