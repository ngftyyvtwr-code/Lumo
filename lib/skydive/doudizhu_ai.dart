
/// 斗地主本地牌理引擎（纯 Dart，确定性算法，不依赖模型猜牌）。
///
/// 牌值编码：
/// 3~10 = 3~10，J=11，Q=12，K=13，A=14，2=16，小王=17，大王=18
/// （15 不使用，3~14 都是顺子合法区间，天然排除了 2 和王）
class DdzCombo {
  final String type; // single/pair/triple/triple1/triple2/straight/pairs/plane/plane1/plane2/four2/four2p/bomb/rocket
  final int main; // 比较大小用的主牌点数（顺子/连对/飞机取最大那张）
  final int chainLen; // 连续段长度（顺子/连对/飞机有意义）
  final List<int> cards; // 该组合包含的具体牌值（降序）

  DdzCombo({
    required this.type,
    required this.main,
    required this.cards,
    this.chainLen = 1,
  }) {
    cards.sort((a, b) => b.compareTo(a));
  }

  int get len => cards.length;

  String get typeLabel {
    switch (type) {
      case 'single':
        return '单张';
      case 'pair':
        return '对子';
      case 'triple':
        return '三张';
      case 'triple1':
        return '三带一';
      case 'triple2':
        return '三带二';
      case 'straight':
        return '顺子';
      case 'pairs':
        return '连对';
      case 'plane':
        return '飞机';
      case 'plane1':
        return '飞机带翅膀';
      case 'plane2':
        return '飞机带对';
      case 'four2':
        return '四带二';
      case 'four2p':
        return '四带两对';
      case 'bomb':
        return '炸弹';
      case 'rocket':
        return '王炸';
      default:
        return type;
    }
  }

  /// 能否压过 [target]（target 为 null 表示自由出牌，任何合法牌型都能出）
  bool beats(DdzCombo? target) {
    if (target == null) return true;
    if (type == 'rocket') return target.type != 'rocket';
    if (target.type == 'rocket') return false;
    if (type == 'bomb') {
      if (target.type != 'bomb') return true;
      return main > target.main;
    }
    if (target.type == 'bomb') return false;
    if (type != target.type) return false;
    if (type == 'straight' || type == 'pairs' || type == 'plane' || type == 'plane1' || type == 'plane2') {
      if (chainLen != target.chainLen) return false;
    }
    return main > target.main;
  }

  String describe() {
    final cs = cards.map(rankLabel).join(' ');
    return '$typeLabel($cs)';
  }
}

/// 牌值转中文/习惯标签（10 显示为 10，J/Q/K/A/2/王清晰区分）
String rankLabel(int r) {
  switch (r) {
    case 11:
      return 'J';
    case 12:
      return 'Q';
    case 13:
      return 'K';
    case 14:
      return 'A';
    case 16:
      return '2';
    case 17:
      return '小王';
    case 18:
      return '大王';
    default:
      return r.toString();
  }
}

/// 解析手牌/出牌字符串为牌值列表（降序）。
/// 支持："大王 小王 2 2 A K Q J 10 9"、"2♠ 2♥ A♠"、"222AA"（含 10 时按两位解析）、"JOKER"（单王默认小王）等。
List<int> parseDdzCards(String s) {
  final out = <int>[];
  var u = s
      .replaceAll('大王', 'B')
      .replaceAll('小王', 'R')
      .replaceAll(RegExp(r'joker', caseSensitive: false), 'R');
  u = u.replaceAll(RegExp(r'[♠♥♣♦♤♡♢♧,，、/|_（）()\[\]\s]'), '');
  var i = 0;
  while (i < u.length) {
    if (i + 1 < u.length && u[i] == '1' && u[i + 1] == '0') {
      out.add(10);
      i += 2;
      continue;
    }
    final c = u[i];
    i++;
    if (c == 'B') {
      out.add(18);
    } else if (c == 'R' || c == 'X' || c == 'x') {
      out.add(17);
    } else if (c == 'J' || c == 'j') {
      out.add(11);
    } else if (c == 'Q' || c == 'q') {
      out.add(12);
    } else if (c == 'K' || c == 'k') {
      out.add(13);
    } else if (c == 'A' || c == 'a') {
      out.add(14);
    } else if (c == '2') {
      out.add(16);
    } else {
      final n = int.tryParse(c);
      if (n != null && n >= 3 && n <= 9) out.add(n);
    }
  }
  out.sort((a, b) => b.compareTo(a));
  return out;
}

String cardsLabel(List<int> cards) {
  final c = List<int>.from(cards)..sort((a, b) => b.compareTo(a));
  return c.map(rankLabel).join(' ');
}

/// 识别一组具体牌是什么牌型（若整手牌正好构成一手合法牌型则返回之，否则 null）
DdzCombo? identifyDdzCombo(List<int> input) {
  if (input.isEmpty) return null;
  final cards = List<int>.from(input)..sort((a, b) => b.compareTo(a));
  final cnt = <int, int>{};
  for (final c in cards) {
    cnt[c] = (cnt[c] ?? 0) + 1;
  }
  final distinct = cnt.keys.toList()..sort((a, b) => b.compareTo(a));
  final n = cards.length;

  if (n == 2 && cnt[17] == 1 && cnt[18] == 1) {
    return DdzCombo(type: 'rocket', main: 18, cards: cards, chainLen: 1);
  }
  if (n == 1) return DdzCombo(type: 'single', main: cards[0], cards: cards);
  if (n == 2 && distinct.length == 1) {
    return DdzCombo(type: 'pair', main: distinct[0], cards: cards);
  }
  if (n == 3 && distinct.length == 1) {
    return DdzCombo(type: 'triple', main: distinct[0], cards: cards);
  }
  if (n == 4) {
    if (distinct.length == 1) {
      return DdzCombo(type: 'bomb', main: distinct[0], cards: cards);
    }
    if (distinct.length == 2) {
      for (final r in distinct) {
        if (cnt[r] == 3) return DdzCombo(type: 'triple1', main: r, cards: cards);
      }
    }
  }
  if (n == 5 && distinct.length == 2) {
    for (final r in distinct) {
      if (cnt[r] == 3) return DdzCombo(type: 'triple2', main: r, cards: cards);
    }
  }
  if (n == 6 && distinct.length == 2 && cnt.values.contains(4)) {
    return DdzCombo(
        type: 'four2', main: cnt.entries.firstWhere((e) => e.value == 4).key, cards: cards);
  }
  if (n == 8 && cnt.values.contains(4)) {
    final fourR = cnt.entries.firstWhere((e) => e.value == 4).key;
    // 四带两对：剩余 4 张正好是两对（或允许两张单牌走 four2，按 8 张需 2 对）
    final restCounts = cnt.entries.where((e) => e.key != fourR).map((e) => e.value).toList();
    if (restCounts.length == 2 && restCounts.every((v) => v == 2)) {
      return DdzCombo(type: 'four2p', main: fourR, cards: cards);
    }
  }

  bool okStraightRank(int r) => r >= 3 && r <= 14;

  // 纯顺子
  if (n >= 5 && distinct.every(okStraightRank) && distinct.every((r) => cnt[r] == 1)) {
    bool consec = true;
    for (var k = 0; k < distinct.length - 1; k++) {
      if (distinct[k] - 1 != distinct[k + 1]) consec = false;
    }
    if (consec) {
      return DdzCombo(
          type: 'straight',
          main: distinct.first,
          chainLen: n,
          cards: cards);
    }
  }

  // 纯连对
  if (n >= 6 && n % 2 == 0 && distinct.every(okStraightRank) && distinct.every((r) => cnt[r] == 2)) {
    var consec = true;
    for (var k = 0; k < distinct.length - 1; k++) {
      if (distinct[k] - 1 != distinct[k + 1]) consec = false;
    }
    if (consec) {
      return DdzCombo(
          type: 'pairs',
          main: distinct.first,
          chainLen: distinct.length,
          cards: cards);
    }
  }

  // 飞机（不带翼 / 带单翼 / 带对翼）
  final triples = cnt.entries
      .where((e) => e.value >= 3 && okStraightRank(e.key))
      .map((e) => e.key)
      .toList()
    ..sort((a, b) => b.compareTo(a));
  if (triples.isNotEmpty) {
    // 找连续的三张段（允许某个四张牌也提供三张）
    for (var start = 0; start < triples.length; start++) {
      for (var end = start + 1; end < triples.length; end++) {
        final chain = triples.sublist(start, end + 1);
        var consec = true;
        for (var k = 0; k < chain.length - 1; k++) {
          if (chain[k] - 1 != chain[k + 1]) consec = false;
        }
        if (!consec) continue;
        final len = chain.length;
        final topMain = chain.first;
        final rem = <int, int>{...cnt};
        for (final r in chain) {
          rem[r] = rem[r]! - 3;
          if (rem[r] == 0) rem.remove(r);
        }
        final remTotal = rem.values.fold<int>(0, (s, v) => s + v);
        if (remTotal != n - 3 * len) continue;
        if (remTotal == 0 && len >= 2) {
          return DdzCombo(type: 'plane', main: topMain, chainLen: len, cards: cards);
        }
        if (remTotal == len && len >= 2) {
          // 单翅膀不能恰好拼成整对？允许拆对当翅膀在多数斗地主里可行；只要求每个翅膀单张即可
          return DdzCombo(type: 'plane1', main: topMain, chainLen: len, cards: cards);
        }
        if (remTotal == 2 * len && len >= 2 && rem.values.every((v) => v % 2 == 0)) {
          return DdzCombo(type: 'plane2', main: topMain, chainLen: len, cards: cards);
        }
      }
    }
  }
  return null;
}

/// 从手牌枚举所有合法出牌（target 不为 null 时只返回能压过它的牌型）。
/// 翅膀自动搭配最小废牌，避免把大牌浪费在翅膀上。
List<DdzCombo> generateDdzPlays(List<int> hand, DdzCombo? target) {
  final cnt = <int, int>{};
  for (final c in hand) {
    cnt[c] = (cnt[c] ?? 0) + 1;
  }
  final out = <String, DdzCombo>{};

  void add(DdzCombo c) {
    if (!c.beats(target)) return;
    final key = '${c.type}:${c.main}:${c.chainLen}:${c.cards.join(',')}';
    out[key] = c;
  }

  final allRanksDesc = cnt.keys.toList()..sort((a, b) => b.compareTo(a));
  final allRanksAsc = List<int>.from(allRanksDesc)..sort();

  bool straightOk(int r) => r >= 3 && r <= 14;

  // 单张、对子、三张、炸弹
  for (final r in allRanksDesc) {
    add(DdzCombo(type: 'single', main: r, cards: [r]));
    if (cnt[r]! >= 2) add(DdzCombo(type: 'pair', main: r, cards: [r, r]));
    if (cnt[r]! >= 3) {
      add(DdzCombo(type: 'triple', main: r, cards: [r, r, r]));
      // 三带一：优先带最小的非本点牌（给 2 个候选：最小单牌、最小整体牌）
      final wings1 = allRanksAsc.where((w) => w != r && cnt[w]! >= 1).toList();
      if (wings1.isNotEmpty) {
        final w1 = wings1.first;
        add(DdzCombo(type: 'triple1', main: r, cards: [r, r, r, w1]));
        // 若最小翅膀恰好在一个对子里，也可以考虑拆；默认拆最小即可
      }
      final wings2 = allRanksAsc.where((w) => w != r && cnt[w]! >= 2).toList();
      if (wings2.isNotEmpty) {
        final w2 = wings2.first;
        add(DdzCombo(type: 'triple2', main: r, cards: [r, r, r, w2, w2]));
      }
    }
    if (cnt[r]! >= 4) {
      add(DdzCombo(type: 'bomb', main: r, cards: [r, r, r, r]));
      // 四带二（非炸弹，策略层会重罚拆炸弹）
      final w = allRanksAsc.where((x) => x != r && cnt[x]! >= 1).toList();
      if (w.length >= 2) {
        add(DdzCombo(type: 'four2', main: r, cards: [r, r, r, r, w[0], w[1]]));
      }
      final wp = allRanksAsc.where((x) => x != r && cnt[x]! >= 2).toList();
      if (wp.length >= 2) {
        add(DdzCombo(type: 'four2p', main: r, cards: [r, r, r, r, wp[0], wp[0], wp[1], wp[1]]));
      }
    }
  }

  // 王炸
  if ((cnt[17] ?? 0) >= 1 && (cnt[18] ?? 0) >= 1) {
    add(DdzCombo(type: 'rocket', main: 18, cards: [18, 17]));
  }

  // 连续段（顺子 3~14）
  final straightRanks = allRanksAsc.where(straightOk).toList();
  for (var a = 0; a < straightRanks.length; a++) {
    for (var b = a + 4; b < straightRanks.length; b++) {
      final run = straightRanks.sublist(a, b + 1);
      var ok = true;
      for (var k = 0; k < run.length - 1; k++) {
        if (run[k + 1] - run[k] != 1) ok = false;
      }
      if (!ok) break;
      add(DdzCombo(type: 'straight', main: run.last, chainLen: run.length, cards: run));
    }
  }

  // 连对（3 对起，3~14）
  for (var a = 0; a < straightRanks.length; a++) {
    final r0 = straightRanks[a];
    if (cnt[r0]! < 2) continue;
    final run = <int>[r0];
    for (var b = a + 1; b < straightRanks.length; b++) {
      final r = straightRanks[b];
      if (r != run.last + 1 || cnt[r]! < 2) break;
      run.add(r);
    }
    for (var l = 3; l <= run.length; l++) {
      final sub = run.sublist(0, l);
      add(DdzCombo(
          type: 'pairs',
          main: sub.last,
          chainLen: l,
          cards: [for (final r in sub) ...[r, r]]));
    }
  }

  // 飞机（2 组三张起，3~14）
  final tripleRanks = allRanksAsc.where((r) => straightOk(r) && cnt[r]! >= 3).toList();
  for (var a = 0; a < tripleRanks.length; a++) {
    final run = <int>[tripleRanks[a]];
    for (var b = a + 1; b < tripleRanks.length; b++) {
      final r = tripleRanks[b];
      if (r != run.last + 1) break;
      run.add(r);
    }
    for (var l = 2; l <= run.length; l++) {
      final sub = run.sublist(0, l);
      final triCards = [for (final r in sub) ...[r, r, r]];
      add(DdzCombo(type: 'plane', main: sub.last, chainLen: l, cards: triCards));

      // 飞机带单翅膀：扣除三张本体后，取最小 l 张非本体牌
      final availSingles = <int>[];
      for (final r in allRanksAsc) {
        final left = (cnt[r] ?? 0) - (sub.contains(r) ? 3 : 0);
        for (var k = 0; k < left; k++) {
          availSingles.add(r);
        }
      }
      if (availSingles.length >= l) {
        final wings = availSingles.sublist(0, l);
        add(DdzCombo(
            type: 'plane1',
            main: sub.last,
            chainLen: l,
            cards: [...triCards, ...wings]));
      }

      // 飞机带对翅膀
      final availPairs = <int>[];
      for (final r in allRanksAsc) {
        final left = (cnt[r] ?? 0) - (sub.contains(r) ? 3 : 0);
        if (left >= 2 && !sub.contains(r)) {
          availPairs.add(r);
          availPairs.add(r);
        }
      }
      if (availPairs.length >= 2 * l) {
        add(DdzCombo(
            type: 'plane2',
            main: sub.last,
            chainLen: l,
            cards: [...triCards, ...availPairs.sublist(0, 2 * l)]));
      }
    }
  }

  final list = out.values.toList();
  // 稳定排序：先非炸弹后炸弹（同类型按主牌大小）
  list.sort((a, b) {
    int pri(DdzCombo c) => c.type == 'rocket' ? 2 : (c.type == 'bomb' ? 1 : 0);
    final pa = pri(a), pb = pri(b);
    if (pa != pb) return pa.compareTo(pb);
    if (a.main != b.main) return a.main.compareTo(b.main);
    return a.len.compareTo(b.len);
  });
  return list;
}

/// 估算一手牌按斗地主牌理拆完后最少需要几手出完（多策略贪心取最小，毫秒级）。
/// 思路：优先保留长顺子/连对/飞机（一手清多张），剩下按三张→对子→单张计数，并把单张往三张里塞减少手数。
int estimateMinHands(List<int> hand) {
  if (hand.isEmpty) return 0;
  var best = hand.length;
  // 尝试几种贪心优先级：长链优先 / 炸弹保留优先（炸弹算 1 手）
  final configs = [
    {'planeFirst': true, 'straightFirst': true},
    {'straightFirst': true, 'planeFirst': false},
    {'planeFirst': false, 'straightFirst': false},
  ];
  for (final cfg in configs) {
    final rem = <int, int>{};
    for (final c in hand) {
      rem[c] = (rem[c] ?? 0) + 1;
    }
    var hands = 0;

    // 1. 抽取飞机（3~14 连续三张，长度>=2）
    if (cfg['planeFirst'] == true) {
      while (true) {
        final tri = (rem.keys.where((r) => r >= 3 && r <= 14 && rem[r]! >= 3).toList()..sort());
        var picked = <int>[];
        for (var i = 0; i < tri.length; i++) {
          final run = <int>[tri[i]];
          for (var j = i + 1; j < tri.length; j++) {
            if (tri[j] == run.last + 1) {
              run.add(tri[j]);
            } else {
              break;
            }
          }
          if (run.length > picked.length) picked = run;
        }
        if (picked.length < 2) break;
        for (final r in picked) {
          rem[r] = rem[r]! - 3;
          if (rem[r]! <= 0) rem.remove(r);
        }
        hands++;
      }
    }

    // 2. 抽取纯顺子（每次取当前最长一条，长度>=5）
    if (cfg['straightFirst'] == true) {
      while (true) {
        List<int> bestRun = [];
        for (var start = 3; start <= 10; start++) {
          final run = <int>[];
          for (var r = start; r <= 14; r++) {
            if ((rem[r] ?? 0) > 0) {
              run.add(r);
            } else {
              break;
            }
          }
          if (run.length >= 5 && run.length > bestRun.length) bestRun = run;
        }
        if (bestRun.length < 5) break;
        for (final r in bestRun) {
          rem[r] = rem[r]! - 1;
          if (rem[r]! <= 0) rem.remove(r);
        }
        hands++;
      }
    }

    // 3. 连对（长度>=3 优先）
    while (true) {
      List<int> bestRun = [];
      for (var start = 3; start <= 12; start++) {
        final run = <int>[];
        for (var r = start; r <= 14; r++) {
          if ((rem[r] ?? 0) >= 2) {
            run.add(r);
          } else {
            break;
          }
        }
        if (run.length >= 3 && run.length > bestRun.length) bestRun = run;
      }
      if (bestRun.length < 3) break;
      for (final r in bestRun) {
        rem[r] = rem[r]! - 2;
        if (rem[r]! <= 0) rem.remove(r);
      }
      hands++;
    }

    // 4. 炸弹（保留为 1 手）
    final bombs = rem.keys.where((r) => rem[r]! == 4).toList();
    for (final b in bombs) {
      rem.remove(b);
      hands++;
    }

    // 5. 三顺带翅膀优化：每有一个三张可吸收 1 个单张或 1 个对子，净减少 1 手（三带X 算 1 手）
    final triples = rem.keys.where((r) => rem[r] == 3).toList()..sort((a, b) => b.compareTo(a));
    var singles = <int>[];
    var pairs = <int>[];
    for (final e in rem.entries) {
      if (e.value == 1) singles.add(e.key);
      if (e.value == 2) pairs.add(e.key);
    }
    singles.sort();
    pairs.sort((a, b) => b.compareTo(a)); // 带翅膀优先带最小的对子 → 但为减少手数带哪个都一样
    hands += triples.length;
    for (var k = 0; k < triples.length; k++) {
      if (pairs.isNotEmpty) {
        pairs.removeLast();
      } else if (singles.isNotEmpty) {
        singles.removeAt(0);
      }
    }
    hands += pairs.length + singles.length;
    if (hands < best) best = hands;
  }
  return best;
}

class DdzDecision {
  final bool pass;
  final List<int> cards; // 要出的具体牌值（pass 时为空）
  final DdzCombo? combo;
  final String reason; // 中文出牌思路
  final int handsAfter; // 预计出完后剩余手数

  DdzDecision({
    required this.pass,
    required this.cards,
    required this.combo,
    required this.reason,
    required this.handsAfter,
  });
}

class DdzInput {
  final List<int> hand;
  final DdzCombo? target; // 需要压过的牌型；null 表示自由出牌
  final bool isLandlord;
  final int landlordLeft; // 地主剩余牌数
  final int mateLeft; // 农民视角队友剩余牌数（地主视角忽略）
  final String lastFrom; // 'opp'（对手出的）/ 'mate'（队友出的）/ 'me'

  DdzInput({
    required this.hand,
    required this.target,
    required this.isLandlord,
    required this.landlordLeft,
    required this.mateLeft,
    this.lastFrom = 'opp',
  });
}

/// 核心决策：结合拆牌规划、保留炸弹、对手报单防守、农民配合得出这一手该怎么打。
DdzDecision decideDdz(DdzInput inp) {
  final hand = List<int>.from(inp.hand)..sort((a, b) => b.compareTo(a));
  final target = inp.target;
  final lzLeft = inp.landlordLeft;
  final mateLeft = inp.mateLeft;

  // 0. 一把出完直接走
  if (target == null || true) {
    final whole = identifyDdzCombo(hand);
    if (whole != null && whole.beats(target)) {
      return DdzDecision(
        pass: false,
        cards: hand,
        combo: whole,
        reason: '这手牌正好一手整牌型能出完（${whole.typeLabel}），直接一把走完赢下这局',
        handsAfter: 0,
      );
    }
  }

  // 1. 农民配合：上一手是队友出的，地主已经 pass 回到我 → 不乱抢队友牌权
  if (!inp.isLandlord && target != null && inp.lastFrom == 'mate') {
    // 队友牌不小（>=Q）或队友快跑完（<=3 张），明显该让队友继续走
    if (target.main >= 12 || mateLeft <= 3) {
      return DdzDecision(
        pass: true,
        cards: const [],
        combo: null,
        reason: '上一手是队友出的${target.typeLabel}，地主都没要，我不拆自己的牌去顶队友，让队友继续走（队友还剩 $mateLeft 张）',
        handsAfter: estimateMinHands(hand),
      );
    }
    // 队友出小牌试探地主，地主也没要：若不需要拆牌就能接且自己剩牌不多，才考虑接，否则也让
    return DdzDecision(
      pass: true,
      cards: const [],
      combo: null,
      reason: '队友刚出的${target.typeLabel}地主不要，我不急着接队友的牌打乱配合，先保存实力（队友剩 $mateLeft 张）',
      handsAfter: estimateMinHands(hand),
    );
  }

  final baseHands = estimateMinHands(hand);
  final plays = generateDdzPlays(hand, target);
  if (plays.isEmpty) {
    return DdzDecision(
      pass: true,
      cards: const [],
      combo: null,
      reason: target == null
          ? '手里没有可出的组合'
          : '手里没有能大过对手这手${target.describe()}的牌（或只能用炸弹），先不出',
      handsAfter: baseHands,
    );
  }

  // 对手危急程度：地主视角看两个对手里最少剩牌（由调用方把地主手数传小值或这里用 lzLeft 辅助）
  final isFree = target == null;
  final oppCritical = isFree
      ? false
      : (inp.isLandlord ? (mateLeft > 0 && mateLeft <= 3) : (lzLeft <= 3));

  final hcAll = <int, int>{};
  for (final x in hand) {
    hcAll[x] = (hcAll[x] ?? 0) + 1;
  }
  final hasRocketInHand = (hcAll[17] ?? 0) >= 1 && (hcAll[18] ?? 0) >= 1;

  // 给每个候选组合打分（分数越低越优）
  double bestScore = double.infinity;
  DdzCombo? bestCombo;
  final scores = <DdzCombo, double>{};

  for (final c in plays) {
    final rem = List<int>.from(hand);
    for (final card in c.cards) {
      rem.remove(card);
    }
    final mAfter = estimateMinHands(rem);
    final deltaHands = mAfter - baseHands; // 负数说明出完后总手数变少

    var score = 0.0;
    score += deltaHands * 95.0; // 核心：能不能把手数打下来

    // 出牌主牌价值（越大越舍不得出）
    double rankCost(int r) {
      if (r == 18) return 70;
      if (r == 17) return 58;
      if (r == 16) return 36; // 2
      if (r == 14) return 20; // A
      if (r == 13) return 14; // K
      return r.toDouble(); // 3~12 牌面值
    }

    if (c.type == 'rocket') {
      score += 520; // 王炸极珍贵
      score += rankCost(18) + rankCost(17);
    } else if (c.type == 'bomb') {
      score += 360; // 普通过炸弹
      score += rankCost(c.main) * 2;
    } else {
      score += rankCost(c.main) * 2.2;
    }

    // ---- 保护性惩罚（不参与 oppCritical 的折扣，危急也尽量不拆王炸和炸弹）----
    double protectPenalty = 0;
    for (final e in hcAll.entries) {
      final br = e.key;
      if (e.value != 4) continue;
      final used = c.cards.where((x) => x == br).length;
      if (used > 0 && used < 4) protectPenalty += 500; // 拆四炸
      if (used == 4 && c.type != 'bomb') protectPenalty += 500; // 四带二把炸弹当普通牌用
    }
    // 拆王炸：手上有双王时，单出大王或单出小王都重罚
    if (hasRocketInHand && c.type != 'rocket') {
      final jokersUsed = c.cards.where((x) => x == 17 || x == 18).length;
      if (jokersUsed > 0) protectPenalty += 850;
    }
    // 拆对子/三张凑单张：优先出真正的散单张，而不是从对子里抽一张
    if (c.type == 'single') {
      final cntR = hcAll[c.main] ?? 1;
      if (cntR == 2) protectPenalty += 65;
      if (cntR >= 3) protectPenalty += 120;
    }

    // 长牌型奖励：顺子/连对/飞机能快速甩小牌
    if (c.type == 'straight' || c.type == 'pairs' || c.type.startsWith('plane')) {
      score -= 65;
    }
    // 三带X 带翅膀的大小：翅膀越小越好（上面的 mAfter 已反映部分，再微调）
    if (c.type == 'triple1' || c.type == 'triple2') {
      final mainCards = [c.main, c.main, c.main];
      final wings = List<int>.from(c.cards);
      for (final m in mainCards) {
        wings.remove(m);
      }
      for (final w in wings) {
        score += rankCost(w) * 3.0; // 小翅膀扣分少，大翅膀扣分多 → 优先甩小翅膀
      }
    }

    // 局势修正：压牌时的紧迫性
    if (!isFree) {
      // 越刚好压得住越省钱（main 只大一点点最好）
      score += (c.main - target.main) * 6.0;
      if (oppCritical) {
        // 对手报单/剩很少牌：危急！降低拦截的心理门槛（让合理大牌敢出手，但仍别乱拆顺/拆炸弹）
        score *= 0.55;
      }
    } else {
      // 自由出牌（首出）：
      // 残局防守：农民视角地主只剩 1 张牌（报单），优先出对子/顺子/三带等非单张牌型
      if (!inp.isLandlord && lzLeft == 1) {
        if (c.type == 'single') {
          score += 180; // 地主报单，尽量不先甩小单张让地主白走
          // 如果非要用单张防报单，出大单张比小单张强（压得住地主手里的大牌）→ 大额奖励高 main
          score -= (c.main - 3) * 12.0;
        } else {
          score -= 60;
        }
      } else {
        // 常规首出：小单张/小对子优先试探出掉，别一上来甩 2 和王
        if (c.type == 'single' || c.type == 'pair') {
          score += (c.main - 3) * 2.0;
        }
      }
      // 地主视角若自己剩牌已经不多且牌权在手，求稳出整牌
      if (inp.isLandlord && baseHands <= 3) {
        score += mAfter * 30.0;
      }
    }

    score += protectPenalty;

    // 若出完这手能清空手牌已在上面拦截；这里额外防止把整手牌只剩一堆散张
    scores[c] = score;
    if (score < bestScore) {
      bestScore = score;
      bestCombo = c;
    }
  }

  final chosen = bestCombo!;

  // ---- 决定「压还是不压」的门槛（不出也是好牌理）----
  if (!isFree) {
    final isBombOrRocket = chosen.type == 'bomb' || chosen.type == 'rocket';
    final rem2 = List<int>.from(hand);
    for (final x in chosen.cards) {
      rem2.remove(x);
    }
    final mAfterReal = estimateMinHands(rem2);
    final breakingStructure = mAfterReal > baseHands;

    if (!oppCritical) {
      if (isBombOrRocket) {
        return DdzDecision(
          pass: true,
          cards: const [],
          combo: null,
          reason: '对手这手${target.describe()}虽然能用${chosen.typeLabel}炸掉，但现在局面还不危急，炸弹留着关键时刻翻盘更值，这手不出',
          handsAfter: baseHands,
        );
      }
      final jokersUsed =
          chosen.cards.where((x) => x == 17 || x == 18).length;
      if (hasRocketInHand && jokersUsed > 0 && chosen.type != 'rocket') {
        return DdzDecision(
          pass: true,
          cards: const [],
          combo: null,
          reason: '手里握着完整王炸，绝不拆王炸单出一张王去管对手的${target.describe()}，王炸留作终极底牌，这手不出',
          handsAfter: baseHands,
        );
      }
      // 为了压一手无关痛痒的牌把顺子/牌型拆乱（手数反而变多）→ 放弃
      if (breakingStructure && mAfterReal - baseHands >= 2) {
        return DdzDecision(
          pass: true,
          cards: const [],
          combo: null,
          reason: '要用${chosen.typeLabel}压对手这手就得拆散手里的顺子/整牌，出完总手数会从 $baseHands 手变成 $mAfterReal 手，太亏，先不出保存牌型',
          handsAfter: baseHands,
        );
      }
      // 用王去管小牌且自己牌还很散（>6 手）时不出，王要留着抢关键牌权
      if (chosen.main >= 17 && baseHands >= 6 && target.main <= 14) {
        return DdzDecision(
          pass: true,
          cards: const [],
          combo: null,
          reason: '对手才出${target.describe()}，我用${rankLabel(chosen.main)}去管有点杀鸡用牛刀，后面还要用它压大牌/抢出牌权，这手先不出',
          handsAfter: baseHands,
        );
      }
    }

    // 构造压牌思路说明
    final remHands = estimateMinHands(rem2);
    String why;
    if (oppCritical) {
      why = '对手只剩很少牌快走了（危急），必须拦下这手${target.describe()}，用${chosen.typeLabel}压住抢回出牌权';
    } else if (chosen.type == 'bomb') {
      why = '这手对手给的牌很硬，普通牌管不起，动用小炸弹${chosen.typeLabel}压住并抢回出牌权，后面还剩约 $remHands 手';
    } else if (chosen.type == 'rocket') {
      why = '用王炸压住对手关键一手，直接扭转牌权（后面约 $remHands 手）';
    } else if (mAfterReal < baseHands) {
      why = '用${chosen.describe()}刚好大过上家的${target.describe()}，出手后手牌结构更顺（手数从 $baseHands 降到 $remHands）';
    } else {
      why = '用最小的代价 ${chosen.describe()} 管上对手的${target.describe()}，不浪费更大的牌';
    }
    return DdzDecision(
      pass: false,
      cards: chosen.cards,
      combo: chosen,
      reason: why,
      handsAfter: remHands,
    );
  }

  // ---- 自由出牌思路说明 ----
  final rem3 = List<int>.from(hand);
  for (final x in chosen.cards) {
    rem3.remove(x);
  }
  final mAfterFree = estimateMinHands(rem3);
  String whyFree;
  if (chosen.type == 'straight' || chosen.type == 'pairs' || chosen.type.startsWith('plane')) {
    whyFree = '首出先甩${chosen.typeLabel} ${cardsLabel(chosen.cards)}，一次清掉 ${chosen.cards.length} 张中小牌，剩余手牌还有 $mAfterFree 手，大牌（${rankLabel(hand.first)}等）留在手里控场';
  } else if (!inp.isLandlord && lzLeft == 1 && chosen.type != 'single') {
    whyFree = '地主只剩 1 张牌（报单）！优先打${chosen.typeLabel} ${cardsLabel(chosen.cards)}，不给地主出单张逃跑的机会';
  } else if (!inp.isLandlord && lzLeft == 1 && chosen.type == 'single') {
    whyFree = '地主报单（剩 1 张），手里没有对子/连张，挑最大的单张 ${rankLabel(chosen.main)} 顶出去，尽量不让地主的小单牌溜掉';
  } else if (chosen.type == 'triple1' || chosen.type == 'triple2') {
    whyFree = '打${chosen.typeLabel} ${cardsLabel(chosen.cards)}，用三张把手里的小废牌带出去，剩约 $mAfterFree 手';
  } else if (mAfterFree < baseHands) {
    whyFree = '出${chosen.typeLabel} ${cardsLabel(chosen.cards)}，把散牌理顺，剩余手牌从 $baseHands 手降到 $mAfterFree 手';
  } else {
    whyFree = '先出小牌探路：${chosen.typeLabel} ${cardsLabel(chosen.cards)}，把大牌留着后手压牌（剩余约 $mAfterFree 手）';
  }
  return DdzDecision(
    pass: false,
    cards: chosen.cards,
    combo: chosen,
    reason: whyFree,
    handsAfter: mAfterFree,
  );
}

/// 把要出的牌对应到屏幕手牌上的精确点击坐标列表。
///
/// 欢乐斗地主手牌严格按降序从左到右排列（大王/小王在最左，3 在最右），
/// 设最左一张牌露出的中心 X 为 [firstX]，最右一张牌可见区域中心 X 为 [lastX]，
/// 总张数 [total]，重叠手牌的步长 step = (lastX - firstX) / (total - 1)。
/// 第 i 张牌（0-based，按 handDesc 降序）的可见部分点击点取在步长靠左 30% 处，
/// 避免点到后面一张牌上。
List<double> computeCardTapXs({
  required List<int> handDesc,
  required List<int> toPlay,
  required double firstX,
  required double lastX,
}) {
  final n = handDesc.length;
  if (n == 0 || toPlay.isEmpty) return const <double>[];
  final step = n > 1 ? (lastX - firstX) / (n - 1) : 0.0;
  final xs = <double>[];
  for (var k = 0; k < toPlay.length; k++) {
    final target = toPlay[k];
    final priorSame = toPlay.take(k).where((x) => x == target).length;
    var seen = 0;
    var realIdx = -1;
    for (var j = 0; j < n; j++) {
      if (handDesc[j] == target) {
        if (seen == priorSame) {
          realIdx = j;
          break;
        }
        seen++;
      }
    }
    if (realIdx < 0) continue;
    final x = n == 1 ? firstX : (firstX + realIdx * step);
    xs.add(x);
  }
  return xs;
}

/// 解析 `ddz "..."` 里的竖线分隔参数串：
/// hand=2 A K 9 9 | last=9 9 | role=farmer | lz=8 | mate=12 | last_from=opp | fx=560 | lx=1880 | cy=800 | play=1565,595 | pass=830,595 | exec=1
Map<String, String> parseDdzArgs(String spec) {
  final map = <String, String>{};
  for (final seg in spec.split('|')) {
    final s = seg.trim();
    if (s.isEmpty) continue;
    final eq = s.indexOf('=');
    if (eq > 0) {
      final k = s.substring(0, eq).trim().toLowerCase();
      final v = s.substring(eq + 1).trim();
      map[k] = v;
    }
  }
  return map;
}

/// 叫地主 / 抢地主牌力评估（mode=bid）。输出 bid=grab/no_grab 和牌力分析理由。
Map<String, dynamic> evalDdzBid(List<int> hand) {
  final sorted = List<int>.from(hand)..sort((a, b) => b.compareTo(a));
  final cnt = <int, int>{};
  for (final c in sorted) {
    cnt[c] = (cnt[c] ?? 0) + 1;
  }
  final hasRocket = (cnt[17] ?? 0) >= 1 && (cnt[18] ?? 0) >= 1;
  var score = 0.0;
  final highlights = <String>[];
  if (hasRocket) {
    score += 14;
    highlights.add('王炸');
  } else {
    if (cnt[18] == 1) {
      score += 4.5;
      highlights.add('大王');
    }
    if (cnt[17] == 1) {
      score += 3.5;
      highlights.add('小王');
    }
  }
  final bombs = cnt.entries.where((e) => e.value == 4).length;
  if (bombs > 0) {
    score += bombs * 7.5;
    highlights.add('$bombs 个炸弹');
  }
  final twos = cnt[16] ?? 0;
  if (twos > 0) {
    score += twos * 2.5;
    highlights.add('$twos 张 2');
  }
  final aces = cnt[14] ?? 0;
  score += aces * 1.2;
  if (aces >= 2) highlights.add('$aces 张 A');
  final h = estimateMinHands(hand);
  if (h <= 4) {
    score += 4;
    highlights.add('牌型整齐约 $h 手就能出完');
  } else if (h <= 5) {
    score += 1.5;
  } else if (h >= 8) {
    score -= 2.5;
    highlights.add('散牌偏多（约 $h 手）');
  }

  String bid;
  String advice;
  if (score >= 11) {
    bid = 'grab';
    advice = '牌力强（${highlights.join('、')}，综合牌力 $score），果断叫/抢地主';
  } else if (score >= 8) {
    bid = 'caution';
    advice = '牌力中等偏上（${highlights.join('、')}，牌力 $score），如果手上大牌集中在关键张可谨慎叫，否则不抢更稳';
  } else {
    bid = 'no_grab';
    advice = '牌力偏弱（${highlights.isEmpty ? '缺少大牌和炸弹' : highlights.join('、')}，牌力 $score），当农民配合队友胜率更高，建议不叫/不抢';
  }
  return {
    'ok': true,
    'mode': 'bid',
    'bid': bid,
    'score': score,
    'hands_est': h,
    'reason': advice,
  };
}

/// 纯函数：根据 runDdzHint 返回结果 res 和原始参数 m，决定本机自动点击哪一个坐标参数键。
/// 返回 'btn'（叫/抢按钮）、'btn_no'（不叫/不抢按钮）、'nd'（不加倍按钮）、'pass'（不出按钮）、'play'（出牌按钮）或 null（缺必要坐标/不应自动点）。
String? ddzAutoTapTargetKey(Map<String, dynamic> res, Map<String, String> m) {
  if (res['ok'] != true) return null;
  if (res['mode'] == 'double') {
    // 加倍阶段硬保护：只允许点「不加倍」nd，绝不返回 btn 或 pass，防止误触加倍/超级加倍
    return (m['nd'] ?? '').isNotEmpty ? 'nd' : null;
  }
  if (res['mode'] == 'bid') {
    final bid = (res['bid'] ?? '').toString();
    if (bid == 'grab') {
      return (m['btn'] ?? '').isNotEmpty ? 'btn' : null;
    }
    // no_grab / caution：只允许点「不叫/不抢」btn_no，绝不碰叫地主 btn
    return (m['btn_no'] ?? '').isNotEmpty ? 'btn_no' : null;
  }
  if (res['action'] == 'pass') {
    return (m['pass'] ?? '').isNotEmpty ? 'pass' : null;
  }
  return 'play';
}

/// 给工具/DSL 共用的顶层入口：返回结构化 Map（含 pass/cards/reason/taps 坐标等）
Map<String, dynamic> runDdzHint(String spec) {
  final m = parseDdzArgs(spec);
  final hand = parseDdzCards(m['hand'] ?? '');
  if (hand.isEmpty) {
    return {'ok': false, 'error': 'hand 参数为空或没解析出手牌，请按空格分隔给出如 hand=大王 2 2 A K 9 9'};
  }
  if ((m['stage'] ?? '').toLowerCase() == 'double') {
    return {
      'ok': true,
      'mode': 'double',
      'action': 'no_double',
      'cards': '',
      'cards_int': <int>[],
      'reason': '按固定策略不加倍、超级加倍，直接点「不加倍」按钮（nd 参数传入不加倍坐标）',
    };
  }
  if ((m['mode'] ?? '').toLowerCase() == 'bid') {
    return evalDdzBid(hand);
  }
  final lastRaw = (m['last'] ?? '').trim().toLowerCase();
  DdzCombo? target;
  if (lastRaw.isEmpty || lastRaw == 'free' || lastRaw == 'none' || lastRaw == '无') {
    target = null;
  } else {
    final lastCards = parseDdzCards(lastRaw);
    target = identifyDdzCombo(lastCards);
    if (target == null) {
      return {
        'ok': false,
        'error': 'last 里的牌组「$lastRaw」（解析为 ${cardsLabel(lastCards)}）不是单一合法牌型。注意 last 只填当前要压的那一手完整牌型（例如一对 K 写 K K，不要把两家先后出的牌拼一起）。如果拿不准或这手不想压，直接传 force=pass 和 pass=不出按钮x,y 即可快速不出，不必纠结 last。'
      };
    }
    // 校验：手牌里若包含与 last 完全相同的牌不影响判断（自己打过的不在 hand 里）
  }
  final roleRaw = (m['role'] ?? '').toLowerCase();
  final isLandlord = roleRaw == 'landlord' || roleRaw == 'lz' || roleRaw == '地主' || m['is_lz'] == '1';
  final lzLeft = int.tryParse(m['lz'] ?? '') ?? (isLandlord ? hand.length : 15);
  final mateLeft =
      int.tryParse(m['mate'] ?? m['opp'] ?? m['team'] ?? '') ?? 12;
  final lastFromRaw = (m['last_from'] ?? m['from'] ?? '').toLowerCase();
  final lastFrom = lastFromRaw == 'mate' || lastFromRaw == '队友' ? 'mate' : 'opp';

  final forcePass = (m['force'] ?? '').toLowerCase() == 'pass';
  final d = forcePass
      ? DdzDecision(
          pass: true,
          cards: const [],
          combo: null,
          reason: '主动选择不出（force=pass）：这手不跟牌，保留手牌结构与大牌牌权',
          handsAfter: estimateMinHands(hand),
        )
      : decideDdz(DdzInput(
          hand: hand,
          target: target,
          isLandlord: isLandlord,
          landlordLeft: lzLeft,
          mateLeft: mateLeft,
          lastFrom: lastFrom,
        ));

  // 避免 unused 提示，提供手牌最少手数供分析参考
  final result = <String, dynamic>{
    'ok': true,
    'action': d.pass ? 'pass' : 'play',
    'cards': d.pass ? '' : cardsLabel(d.cards),
    'cards_int': d.pass ? <int>[] : List<int>.from(d.cards),
    'combo': d.combo?.typeLabel ?? '',
    'reason': d.reason,
    'hands_est': d.handsAfter,
  };

  // 坐标映射与自动点击参数
  final fx = double.tryParse(m['fx'] ?? '');
  final lx = double.tryParse(m['lx'] ?? '');
  final cy = double.tryParse(m['cy'] ?? '800') ?? 800;
  final playBtn = (m['play'] ?? '').split(',');
  final passBtn = (m['pass'] ?? '').split(',');

  if (!d.pass && fx != null && lx != null && hand.length > 1) {
    final xs = computeCardTapXs(handDesc: hand, toPlay: d.cards, firstX: fx, lastX: lx);
    result['tap_coords'] = [for (final x in xs) '(${x.round()},${cy.round()})'].join(' ; ');
    if (playBtn.length == 2) {
      result['play_btn'] = '(${playBtn[0].trim()},${playBtn[1].trim()})';
    }
  } else if (d.pass && passBtn.length == 2) {
    result['pass_btn'] = '(${passBtn[0].trim()},${passBtn[1].trim()})';
  }
  final targetInfo = target == null ? '自由出牌' : '需压 ${target.typeLabel}(${cardsLabel(target.cards)})';
  result['situation'] = '$targetInfo，${isLandlord ? '我是地主' : '我是农民'}，地主剩 $lzLeft 张';
  return result;
}
