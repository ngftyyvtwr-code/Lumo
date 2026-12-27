import 'dart:async';
import 'dart:convert';

import '../phone_control.dart';
import '../skills.dart';
import '../tools.dart';
import 'doudizhu_ai.dart';
import 'dsl.dart';
import 'safety.dart';
import 'snapshot.dart';

/// 动作回执（规范 2.5）：区分 parsed / authorized / dispatched / executed / verify 阶段。
class DslAck {
  final String id;
  final String phase;
  final String result; // ok | fail | expired | blocked | need_confirm | cancelled | unsupported
  final String code; // E00 ~ E13
  final int ms;
  final Map<String, dynamic> detail;

  const DslAck({
    required this.id,
    required this.phase,
    required this.result,
    required this.code,
    required this.ms,
    this.detail = const {},
  });

  bool get isOk => result == 'ok' && code == 'E00';

  Map<String, dynamic> toJson() => {
        'id': id,
        'phase': phase,
        'result': result,
        'code': code,
        'ms': ms,
        if (detail.isNotEmpty) 'detail': detail,
      };
}

class DslBatchResult {
  final String id;
  final List<DslAck> acks;

  /// 批次以 done 结束
  final bool finished;
  final String? doneMessage;
  final String? errorMessage;

  const DslBatchResult({
    required this.id,
    required this.acks,
    this.finished = false,
    this.doneMessage,
    this.errorMessage,
  });

  bool get allOk => acks.isNotEmpty && acks.every((a) => a.isOk);

  DslAck? get last => acks.isEmpty ? null : acks.last;

  /// 回传给模型 / 展示的紧凑回执
  String get receipt => jsonEncode({
        'id': id,
        'done': finished,
        if (doneMessage != null) 'message': doneMessage,
        if (errorMessage != null) 'batch_error': errorMessage,
        'acks': acks.map((a) => a.toJson()).toList(),
      });

  Map<String, dynamic> toJson() => {
        'id': id,
        'acks': acks.map((a) => a.toJson()).toList(),
        'finished': finished,
        if (doneMessage != null) 'message': doneMessage,
      };
}

typedef DslConfirmCallback = Future<bool> Function(
    DslAction action, SafetyDecision safety);
typedef DslAskCallback = Future<bool> Function(String question, int ttlMs);

/// 本地回放技能的回调：name 为技能名或标识，args 为参数覆盖。返回 map 至少含 ok(bool)，
/// 可选 summary / code / last_shot / w / h / x / y / done / total / cancelled。
typedef DslRunSkillCallback = Future<Map<String, dynamic>> Function(
    String name, Map<String, String> args);

/// 生成给人看的简短动作描述（悬浮胶囊、进度提示用）
String describeDslAction(DslAction a) {
  switch (a.verb) {
    case 'tap':
      return '点击 ${a.selector?.display ?? ''}'.trim();
    case 'press':
      return '长按 ${a.selector?.display ?? ''}'.trim();
    case 'swipe':
      return '滑动屏幕 (${a.fromX},${a.fromY})→(${a.toX},${a.toY})';
    case 'type':
      final t = a.text ?? '';
      return '输入「${t.length > 14 ? '${t.substring(0, 14)}…' : t}」';
    case 'key':
      return '按键 ${a.keyName ?? ''}';
    case 'scroll':
      return '滚动 ${a.dir ?? 'down'}';
    case 'open':
      return '打开 ${a.text ?? ''}';
    case 'wait':
      return '等待 ${a.waitMs ?? 0}ms';
    case 'shot':
    case 'screenshot':
      return a.rect != null ? '局部截图 ${a.rect}' : '全屏截图';
    case 'ask':
      return '询问确认：${a.text ?? ''}';
    case 'remember':
      return '写入记忆';
    case 'ddz':
      return '斗地主出牌决策（本地牌理引擎）';
    case 'skill':
      return '本地回放技能：${a.text ?? ''}';
    case 'call':
      return '调用工具 ${a.toolName ?? a.text ?? ''}';
    case 'done':
      return '收尾完成';
    default:
      return '执行 ${a.verb}';
  }
}

/// DSL 执行器 / 调度器：TTL、页面绑定（at/hash）、幂等去重、限速、Safety、回执。
class DslExecutor {
  final DslConfirmCallback? confirm;
  final DslAskCallback? ask;
  bool autoApproveAll;

  /// 本地记忆回调：remember 动词写入记忆，call memory_save / memory_forget 走这里
  final bool Function(String text)? addMemory;
  final int Function(String keyword)? removeMemoryByKeyword;

  /// 每执行一个动作前检查：返回 true 则立刻停止后续动作（供手动停止/插话打断/悬浮停止）
  final bool Function()? shouldStop;

  /// 若当前处于暂停态，阻塞等待直到恢复（供悬浮胶囊/通知「暂停/继续」）
  final Future<void> Function()? waitIfPaused;

  /// 动作开始前的进度回调（更新悬浮胶囊与前台通知）
  final void Function(String stepText)? onProgress;

  /// 回放技能的回调（由聊天页注入，内部会建独立 DslExecutor 保证幂等隔离）
  final DslRunSkillCallback? runSkill;

  /// 本地非屏幕工具桥（用于在 DSL 里通过 call 调 skill_list / skill_save）
  final Future<String> Function(String tool, String rawArgs)? runLocalTool;

  /// 动作执行前守卫（防乱切 App、拦截全局 Home/最近任务、防自身界面盲触）：返回非 null Map 则拦截并作为回执 detail
  final Future<Map<String, dynamic>?> Function(DslAction action)? guardAction;

  /// 本地工具调用守卫（如 phone_open_app / phone_global）：返回非 null 字符串则作为工具结果直接回喂模型
  final Future<String?> Function(String name, Map<String, dynamic> args)? switchGuard;

  /// 权限策略回调（新权限档「仅可查看 / 工作区内修改 / 完全权限」+ 手机操控确认）：
  /// 返回 'allow' / 'ask' / 'deny'；为 null 时沿用安全引擎默认判定。
  /// 参数：动词、是否手机操控类动作、是否只读动作、安全等级、安全引擎是否已放行。
  final String? Function(
    String verb,
    bool isPhone,
    bool readOnlyAction,
    String level,
    bool safetyAllowed,
  )? policyDecide;

  DslExecutor({
    this.confirm,
    this.ask,
    this.autoApproveAll = false,
    this.addMemory,
    this.removeMemoryByKeyword,
    this.shouldStop,
    this.waitIfPaused,
    this.onProgress,
    this.runSkill,
    this.runLocalTool,
    this.guardAction,
    this.switchGuard,
    this.policyDecide,
  });

  int _seq = 0;
  UiSnapshot? _snapshot;

  /// 仅测试用：直接注入一份界面快照，避免走原生 dump
  void debugSetSnapshot(UiSnapshot snap) {
    _snapshot = snap;
  }
  DateTime? _lastUiActionAt;
  final Map<String, DslBatchResult> _done = {};
  final List<String> _doneOrder = [];

  /// 最近一次截图拿到的真实屏幕尺寸（当前横竖屏方向下的像素）。
  /// 无障碍 dump 里的 w/h 在横竖屏切换时偶尔会滞后，坐标越界校验用两者取并集。
  int? _shotW;
  int? _shotH;

  /// 最近一张截图（用于「没有发生任何操作时的重复 shot 直接复用」）。
  /// 任何会改变屏幕的动作执行前都会清空它，避免把过期的画面当成当前画面。
  _ShotInfo? _lastShot;

  /// 最近一次发布的快照（seq/hash 即当前有效的页面绑定基准）
  UiSnapshot? get snapshot => _snapshot;

  /// 抓取当前屏幕并发布为新快照（seq 递增，旧 @节点引用随之失效）。
  /// 两种瞬时失败会等待后重试（不去抢占 seq）：
  /// 1) 页面刚切换时无障碍语义树还没就绪（节点 0 个）；
  /// 2) 系统正在重绑无障碍服务（部分机型会周期性 unbind/bind，约 1 秒窗口内
  ///    dump 返回「无障碍服务未开启或未连接」）。
  Future<UiSnapshot?> refreshSnapshot() async {
    for (var attempt = 0; attempt < 12; attempt++) {
      if (shouldStop?.call() == true) return null;
      final res = await PhoneControl.call('dump');
      try {
        final j = jsonDecode(res);
        if (j is! Map || j['ok'] != true) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
          continue;
        }
        final snap = UiSnapshot.fromDump(Map<String, dynamic>.from(j), _seq + 1);
        if (snap.nodes.isEmpty && attempt < 11) {
          await Future<void>.delayed(const Duration(milliseconds: 350));
          continue;
        }
        _seq++;
        _snapshot = snap;
        return _snapshot;
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
    }
    return null;
  }

  /// 提交一个已解析的批次并执行。同一个 [id] 重复提交返回原回执、不重复执行。
  Future<DslBatchResult> submit(DslBatch batch, {String? id}) async {
    final batchId = id ?? 'b_${DateTime.now().microsecondsSinceEpoch}';
    final cached = _done[batchId];
    if (cached != null) return cached; // 幂等

    _snapshot ??= await refreshSnapshot();
    final receive = DateTime.now(); // 本机接收时刻：TTL 从这里起算
    // 多动作批次给足整批预算（如模型单独挂 ttl=700 或一批连点 6~8 张牌时），
    // 避免前几个动作跑完后，后面的动作因距批次开始超过 ttl 而集体 E03 过期。
    var sumTtl = 0;
    for (final a in batch.actions) {
      sumTtl += a.effectiveTtl;
    }
    final batchBudgetMs = sumTtl.clamp(5000, 60000);
    final acks = <DslAck>[];
    var finished = false;
    String? doneMessage;

    for (var i = 0; i < batch.actions.length; i++) {
      final a = batch.actions[i];
      final actionId = batch.actions.length == 1 ? batchId : '$batchId#$i';
      final sw = Stopwatch()..start();
      if (waitIfPaused != null) {
        await waitIfPaused!();
      }
      if (shouldStop != null && shouldStop!()) {
        acks.add(DslAck(
          id: actionId,
          phase: 'dispatched',
          result: 'cancelled',
          code: 'E11',
          ms: sw.elapsedMilliseconds,
          detail: {'error': '任务已被停止（用户/悬浮条/通知栏/插话）'},
        ));
        break;
      }
      onProgress?.call(describeDslAction(a));
      DslAck ack;
      try {
        ack = await _execOne(actionId, a, receive, sw, batchBudgetMs);
      } catch (e) {
        // 单个动作内部抛异常只记该动作失败（E07），绝不把整个批次炸成未捕获异常
        _lastShot = null;
        ack = DslAck(
          id: actionId,
          phase: 'executed',
          result: 'fail',
          code: 'E07',
          ms: sw.elapsedMilliseconds,
          detail: {'error': '动作 ${a.verb} 内部异常：$e'},
        );
      }
      acks.add(ack);
      if (a.verb == 'done' && ack.isOk) {
        finished = true;
        doneMessage = a.text;
        break;
      }
      if (!ack.isOk) break; // 前一动作失败，后续不再执行
    }

    final result = DslBatchResult(
      id: batchId,
      acks: acks,
      finished: finished,
      doneMessage: doneMessage,
    );
    _done[batchId] = result;
    _doneOrder.add(batchId);
    if (_doneOrder.length > 100) {
      final old = _doneOrder.removeAt(0);
      _done.remove(old);
    }
    return result;
  }

  Future<DslAck> _execOne(
      String id, DslAction a, DateTime receive, Stopwatch sw,
      [int? batchBudgetMs]) async {
    DslAck ack(String phase, String result, String code,
            [Map<String, dynamic>? detail]) =>
        DslAck(
          id: id,
          phase: phase,
          result: result,
          code: code,
          ms: sw.elapsedMilliseconds,
          detail: detail ?? const {},
        );

    bool isLocalOnly = a.verb == 'wait' ||
        a.verb == 'noop' ||
        a.verb == 'remember' ||
        a.verb == 'skill';
    // 会改变屏幕的动作：之前那张截图不再代表当前画面，作废（wait/noop/ask/done/shot/remember 不作废）
    if (a.verb != 'shot' &&
        a.verb != 'screenshot' &&
        a.verb != 'wait' &&
        a.verb != 'noop' &&
        a.verb != 'remember' &&
        a.verb != 'ddz' &&
        a.verb != 'ask' &&
        a.verb != 'done') {
      _lastShot = null;
    }
    // ---- TTL 校验（执行前）----
    final effTtl = (batchBudgetMs != null && batchBudgetMs > a.effectiveTtl)
        ? batchBudgetMs
        : a.effectiveTtl;
    DateTime deadline() => receive.add(Duration(milliseconds: effTtl));
    int remainMs() => deadline().difference(DateTime.now()).inMilliseconds;
    if (!isLocalOnly && remainMs() < 100) {
      return ack('authorized', 'expired', 'E03', {
        'remain_ms': remainMs(),
        'ttl': a.effectiveTtl,
      });
    }

    // ---- 本地动作 ----
    if (a.verb == 'wait') {
      var left = a.waitMs ?? 0;
      while (left > 0) {
        final slice = left > 100 ? 100 : left;
        await Future<void>.delayed(Duration(milliseconds: slice));
        left -= slice;
        if (shouldStop?.call() == true) return ack('executed', 'cancelled', 'E11');
        await waitIfPaused?.call();
      }
      if (shouldStop?.call() == true) return ack('executed', 'cancelled', 'E11');
      return ack('executed', 'ok', 'E00');
    }
    if (a.verb == 'noop') return ack('parsed', 'ok', 'E00');
    if (a.verb == 'remember') {
      final t = (a.text ?? '').trim();
      final cb = addMemory;
      if (t.isEmpty || cb == null) {
        return ack('executed', 'fail', 'E02', {'error': '记忆内容为空或记忆功能未接入'});
      }
      final ok = cb(t);
      return ack('executed', ok ? 'ok' : 'fail', ok ? 'E00' : 'E07',
          ok ? {'remembered': t} : {'error': '写入记忆失败'});
    }
    // ---- 本地回放技能宏（零模型轮次，内部仍逐步走 SafetyEngine / shouldStop） ----
    if (a.verb == 'skill') {
      final cb = runSkill;
      if (cb == null) {
        return ack('executed', 'fail', 'E02', {'error': '技能回放功能未接入'});
      }
      try {
        final p = parseSkillSpec(a.text ?? '');
        final out = await cb(p.name, p.args);
        final ok = out['ok'] == true;
        final detail = <String, dynamic>{
          'skill': out['resolved_name'] ?? p.name,
          if (out['title'] != null) 'title': out['title'],
          'done': out['done'] ?? 0,
          'total': out['total'] ?? 0,
          'summary': out['summary'] ?? (ok ? '技能回放完成' : '技能回放失败'),
          if (out['step_results'] != null) 'steps': out['step_results'],
          if (out['last_shot'] is String &&
              (out['last_shot'] as String).isNotEmpty)
            'shot': out['last_shot'],
          if (out['w'] != null) 'w': out['w'],
          if (out['h'] != null) 'h': out['h'],
          if (out['x'] != null) 'x': out['x'],
          if (out['y'] != null) 'y': out['y'],
          'reused': false,
        };
        if (!ok) {
          detail['error'] = out['error'] ?? out['summary'] ?? '技能执行失败';
        }
        // 技能结束后作废外层旧截图缓存，后续 shot 必拍新画面
        _lastShot = null;
        final code = ok
            ? 'E00'
            : (out['cancelled'] == true
                ? 'E11'
                : ((out['code'] ?? 'E07').toString().startsWith('E')
                    ? out['code'].toString()
                    : 'E07'));
        return ack('executed', ok ? 'ok' : 'fail', code, detail);
      } on FormatException catch (e) {
        return ack('executed', 'fail', 'E01', {'error': e.message});
      } catch (e) {
        return ack('executed', 'fail', 'E07', {'error': '技能回放异常：$e'});
      }
    }
    // ---- 斗地主本地牌理引擎：分析思路 + 按参数自动点牌/出牌并回传新截图 ----
    if (a.verb == 'ddz') {
      final spec = (a.text ?? '').trim();
      final m = parseDdzArgs(spec);
      final res = runDdzHint(spec);
      if (res['ok'] != true) {
        return ack('executed', 'fail', 'E02', res);
      }
      final execAuto = (m['exec'] ?? '1').trim() != '0';
      final sw = _shotW ?? 0;
      final sh = _shotH ?? 0;
      final int maxW = sw > 0 ? sw : 99999;
      final int maxH = sh > 0 ? sh : 99999;

      Future<bool> tapPoint(int x, int y) async {
        try {
          final raw = await PhoneControl.call('tap', {'x': x, 'y': y})
              .timeout(const Duration(seconds: 5), onTimeout: () {
            return '{"ok":false,"error":"tap超时"}';
          });
          final j = jsonDecode(raw);
          return j is Map && j['ok'] == true;
        } catch (_) {
          return false;
        }
      }

      (int, int)? parseXY(String? s) {
        if (s == null || s.isEmpty) return null;
        final parts = s.split(',');
        if (parts.length < 2) return null;
        final x = double.tryParse(parts[0].trim());
        final y = double.tryParse(parts[1].trim());
        if (x == null || y == null) return null;
        if (x < 0 || y < 0 || x > maxW + 2 || y > maxH + 2) return null;
        return (x.round(), y.round());
      }

      Future<Map<String, dynamic>?> captureShot() async {
        for (var attempt = 0; attempt < 3; attempt++) {
          try {
            final raw = await PhoneControl.call('shot', null)
                .timeout(const Duration(seconds: 6), onTimeout: () {
              return '{"ok":false,"error":"截图超时"}';
            });
            final mm = jsonDecode(raw);
            if (mm is Map && mm['ok'] == true) {
              final o = Map<String, dynamic>.from(mm);
              final w = (o['w'] as num?)?.toInt() ?? 0;
              final h = (o['h'] as num?)?.toInt() ?? 0;
              final ox = (o['x'] as num?)?.toInt() ?? 0;
              final oy = (o['y'] as num?)?.toInt() ?? 0;
              final fullW = (o['full_w'] as num?)?.toInt() ?? w;
              final fullH = (o['full_h'] as num?)?.toInt() ?? h;
              final bytes = (o['bytes'] as num?)?.toInt() ?? 0;
              final path = (o['path'] ?? '').toString();
              if (fullW > 0 && fullH > 0) {
                _shotW = fullW;
                _shotH = fullH;
              }
              _lastShot = _ShotInfo(
                path: path,
                w: w,
                h: h,
                x: ox,
                y: oy,
                fullW: fullW,
                fullH: fullH,
                bytes: bytes,
                rect: null,
                hash: _snapshot?.hash,
                at: DateTime.now(),
              );
              return o;
            }
            await Future<void>.delayed(const Duration(milliseconds: 450));
          } catch (_) {
            await Future<void>.delayed(const Duration(milliseconds: 450));
          }
        }
        _lastShot = null;
        return null;
      }

      final out = Map<String, dynamic>.from(res);
      if (!execAuto) {
        out['tapped'] = false;
        return ack('executed', 'ok', 'E00', out);
      }

      final tapKey = ddzAutoTapTargetKey(res, m);
      if (tapKey != 'play') {
        // btn / btn_no / nd / pass 或 null：严格按引擎结论点对应类别按钮，绝不混点
        if (tapKey == null) {
          out['tapped'] = false;
          String nextMsg;
          if (res['mode'] == 'double') {
            nextMsg = '加倍阶段固定不加倍：请传 nd=「不加倍」按钮坐标（x,y）后重发 ddz stage=double，或直接 tap 不加倍按钮；绝不点加倍/超级加倍。';
          } else if (res['mode'] == 'bid') {
            final bidStr = (res['bid'] ?? '').toString();
            nextMsg = bidStr == 'grab'
                ? '引擎建议果断叫/抢（bid=grab），但你没给 btn=「叫地主/抢地主」按钮坐标，补 btn=x,y 重发即可自动点。'
                : '引擎建议不抢（bid=$bidStr），需要你给 btn_no=「不叫/不抢」按钮坐标才会自动点（本机绝不会拿你的 btn 乱点叫地主）。请补 btn_no=x,y 或直接 tap 不叫/不抢。';
          } else if (res['action'] == 'pass') {
            nextMsg = '引擎建议不出（pass），但你没给有效 pass=「不出」按钮坐标；自由出牌没有「不出」按钮时切勿乱传 pass，若确实有「不出」按钮请传 pass=x,y。';
          } else {
            nextMsg = '引擎返回无法自动点击的组合，请根据 reason 和最新截图手动操作。';
          }
          out['next'] = nextMsg;
          return ack('executed', 'ok', 'E00', out);
        }
        final bp = parseXY(m[tapKey]);
        if (bp == null) {
          out['tapped'] = false;
          out['next'] = '参数 $tapKey 的坐标格式无效，请写成 $tapKey=1234,595（按最新截图读目标按钮中心像素坐标）';
          return ack('executed', 'ok', 'E00', out);
        }
        final ok = await tapPoint(bp.$1, bp.$2);
        await Future<void>.delayed(const Duration(milliseconds: 650));
        final s = await captureShot();
        out['tapped'] = ok;
        out['tapped_target'] = tapKey;
        if (s != null) {
          out['shot'] = s['path'];
          out['w'] = s['w'];
          out['h'] = s['h'];
          out['x'] = s['x'];
          out['y'] = s['y'];
        }
        return ack('executed', ok ? 'ok' : 'fail', ok ? 'E00' : 'E07', out);
      }

      // action == 'play'：需要 fx、lx、play 按钮坐标
      final fx = double.tryParse(m['fx'] ?? '');
      final lx = double.tryParse(m['lx'] ?? '');
      final cy = double.tryParse(m['cy'] ?? '800') ?? 800;
      final playBtn = parseXY(m['play']);
      final hand = parseDdzCards(m['hand'] ?? '');
      final rawCardsInt = res['cards_int'];
      final toPlay = rawCardsInt is List
          ? rawCardsInt.map((e) => (e as num).toInt()).toList()
          : <int>[];
      if (fx == null || lx == null || playBtn == null || hand.isEmpty || toPlay.isEmpty) {
        out['tapped'] = false;
        out['next'] =
            '引擎已给出思路和 tap_coords，但要自动点牌需补全 fx=最左牌左上角数字X、lx=最右牌左上角数字X、play=出牌按钮X,Y（cy=手牌点击Y，默认800）。补齐后重发这条 ddz 即可自动执行。';
        return ack('executed', 'ok', 'E00', out);
      }
      final minCy = maxW > maxH ? 650.0 : 100.0; // 横屏手牌区在 y>=650，防止误点上方出牌/加倍按钮
      final xs = computeCardTapXs(
        handDesc: hand,
        toPlay: toPlay,
        firstX: fx,
        lastX: lx,
      );
      if (xs.length != toPlay.length ||
          xs.any((x) => x < 0 || x > maxW + 2) ||
          cy < minCy ||
          cy > maxH + 2) {
        out['tapped'] = false;
        out['error_detail'] =
            '点牌坐标超出安全手牌区（maxW=$maxW, maxH=$maxH，横屏要求 cy 在 650~1080 之间、推荐 800；你填的 cy=$cy）。请按原屏像素修正 fx/lx/cy 后重发';
        return ack('executed', 'fail', 'E02', out);
      }
      // 先点手牌把牌选中（逐张留 110ms 间隔让游戏识别高亮）
      var cardsOk = true;
      for (final x in xs) {
        final okOne = await tapPoint(x.round(), cy.round());
        if (!okOne) cardsOk = false;
        await Future<void>.delayed(const Duration(milliseconds: 110));
      }
      await Future<void>.delayed(const Duration(milliseconds: 180));
      final playOk = await tapPoint(playBtn.$1, playBtn.$2);
      await Future<void>.delayed(const Duration(milliseconds: 700));
      final s = await captureShot();
      out['tapped'] = cardsOk && playOk;
      out['tapped_cards'] = xs.length;
      if (s != null) {
        out['shot'] = s['path'];
        out['w'] = s['w'];
        out['h'] = s['h'];
        out['x'] = s['x'];
        out['y'] = s['y'];
      }
      out['next'] = '已按思路点选并点击出牌按钮；若最新截图里手牌没变化，说明个别牌没选中或「牌型不符合规则」，请重新读手牌再发 ddz。';
      return ack('executed', (cardsOk && playOk) ? 'ok' : 'fail',
          (cardsOk && playOk) ? 'E00' : 'E07', out);
    }

    if (a.verb == 'done') {
      return ack('executed', 'ok', 'E00', {'message': a.text, 'done': true});
    }
    // ---- 本地插件工具调用（call 工具名 ["参数JSON"]，如 NetPen 插件 netpen_*）----
    // 不需要读屏快照；除「自动同意所有工具」外，每次调用都要用户确认。
    if (a.verb == 'call') {
      final tool = a.toolName ?? a.text ?? '';
      final argStr = a.toolArgs ?? '{}';
      // 记忆类工具直接本地处理，不弹确认
      if (tool == 'memory_save') {
        String content = argStr;
        try {
          final j = jsonDecode(argStr);
          if (j is Map) content = (j['content'] ?? j['text'] ?? '').toString();
        } catch (_) {}
        final ok = addMemory != null && addMemory!(content);
        return ack('executed', ok ? 'ok' : 'fail', ok ? 'E00' : 'E07',
            ok ? {'remembered': content.trim()} : {'error': '内容为空或未接入记忆'});
      }
      if (tool == 'memory_forget') {
        String kw = argStr;
        try {
          final j = jsonDecode(argStr);
          if (j is Map) kw = (j['keyword'] ?? '').toString();
        } catch (_) {}
        final n = removeMemoryByKeyword != null ? removeMemoryByKeyword!(kw) : 0;
        return ack('executed', 'ok', 'E00', {'removed': n});
      }
      if (tool == 'skill_list' || tool == 'skill_save') {
        final localCb = runLocalTool;
        if (localCb == null) {
          return ack('executed', 'fail', 'E02', {'error': '本地技能工具未接入'});
        }
        String res;
        try {
          res = await localCb(tool, argStr);
        } catch (e) {
          res = '{"ok":false,"error":"$e"}';
        }
        final outRes = res.length > 4000 ? '${res.substring(0, 4000)}…（已截断）' : res;
        var ok = true;
        try {
          final m = jsonDecode(res);
          if (m is Map && m['ok'] == false) ok = false;
        } catch (_) {}
        return ack('executed', ok ? 'ok' : 'fail', ok ? 'E00' : 'E02',
            {'tool': tool, 'result': outRes, 'verified': ok});
      }
      if (tool == 'skill_run') {
        final cb = runSkill;
        if (cb == null) {
          return ack('executed', 'fail', 'E02', {'error': '技能回放功能未接入'});
        }
        try {
          final j = jsonDecode(argStr);
          final m = j is Map ? Map<String, dynamic>.from(j) : <String, dynamic>{};
          final name = (m['name'] ?? m['skill'] ?? '').toString();
          final args = <String, String>{};
          if (m['args'] is Map) {
            (m['args'] as Map).forEach((k, v) {
              if (v != null) args[k.toString()] = v.toString();
            });
          }
          final out = await cb(name, args);
          final ok = out['ok'] == true;
          _lastShot = null;
          return ack('executed', ok ? 'ok' : 'fail', ok ? 'E00' : 'E07', {
            if (!ok) 'error': out['error'] ?? out['summary'] ?? '技能回放失败',
            'summary': out['summary'] ?? '',
            'done': out['done'] ?? 0,
            'total': out['total'] ?? 0,
            if (out['last_shot'] is String &&
                (out['last_shot'] as String).isNotEmpty)
              'shot': out['last_shot'],
          });
        } catch (e) {
          return ack('executed', 'fail', 'E02', {'error': 'skill_run 参数解析失败：$e'});
        }
      }
      if (!autoApproveAll) {
        const d = SafetyDecision('L1', 'require_user', '调用本地插件工具');
        final okc = confirm != null ? await confirm!(a, d) : false;
        if (!okc) {
          return ack('authorized', 'cancelled', 'E11', {'tool': tool});
        }
      }
      String res;
      try {
        res = await runTool(tool, argStr, switchGuard: switchGuard);
      } catch (e) {
        res = '{"ok":false,"error":"工具执行异常：$e"}';
      }
      var ok = true;
      String? err;
      try {
        final m = jsonDecode(res);
        if (m is Map && m['ok'] == false) {
          ok = false;
          err = (m['error'] ?? '执行失败').toString();
        }
      } catch (_) {}
      final outRes = res.length > 4000 ? '${res.substring(0, 4000)}…（已截断）' : res;
      if (!ok) {
        return ack('executed', 'fail', 'E07', {
          'tool': tool,
          'error': err ?? '执行失败',
          'result': outRes,
        });
      }
      return ack('executed', 'ok', 'E00', {
        'tool': tool,
        'result': outRes,
        'verified': true,
      });
    }

    // ---- 截图回传（shot / screenshot，对应规范附录 B「视觉补充（按需）」）----
    // 不依赖无障碍节点树：Unity 游戏 / SurfaceView / 自绘界面也能用。
    // 回执带上图片路径、像素尺寸、裁剪偏移和当前快照 seq/hash（视觉数据必须携带版本标识）。
    // rect=(x1,y1,x2,y2)：只截屏幕上的这块区域（局部放大看手牌 / 小字）。
    if (a.verb == 'shot' || a.verb == 'screenshot') {
      final snapNow = _snapshot;
      final rectStr = a.rect?.join(',');

      // 自上次截图后没有任何会改屏的动作、且距上次截图不到 700ms（系统限流窗口内）：
      // 直接复用上一张图（不重复调系统截图，避开约 1 秒 1 次的限流；回执标 reused=true）。
      // 注意：不能拿无障碍快照 hash 当「屏幕没变」的依据——游戏/自绘界面的节点树
      // 基本恒定（hash 不变），但画面其实已经变了，会导致一直复用旧图。
      final last = _lastShot;
      final withinWindow = last != null &&
          DateTime.now().difference(last.at) <
              const Duration(milliseconds: 700);
      if (last != null &&
          last.path.isNotEmpty &&
          last.rect == rectStr &&
          withinWindow) {
        _shotW = last.fullW;
        _shotH = last.fullH;
        return ack('executed', 'ok', 'E00', {
          'shot': last.path,
          'w': last.w,
          'h': last.h,
          'x': last.x,
          'y': last.y,
          'full_w': last.fullW,
          'full_h': last.fullH,
          'bytes': last.bytes,
          if (snapNow != null) 'seq': snapNow.seq,
          if (snapNow != null) 'hash': snapNow.hash,
          'reused': true,
          'verified': true,
        });
      }

      // 系统限流（约 1 秒 1 次）会自动等 450ms 重试，最多重试 2 次
      var out = <String, dynamic>{'ok': false, 'error': '截图失败'};
      for (var attempt = 0; attempt < 3; attempt++) {
        try {
          final raw = await PhoneControl.call(
                  'shot', rectStr == null ? null : {'rect': rectStr})
              .timeout(const Duration(seconds: 6), onTimeout: () {
            return '{"ok":false,"error":"截图超时（6秒无回调）"}';
          });
          final m = jsonDecode(raw);
          out = m is Map
              ? Map<String, dynamic>.from(m)
              : {'ok': false, 'error': raw};
        } catch (e) {
          out = {'ok': false, 'error': '截图异常：$e'};
        }
        if (out['ok'] == true) break;
        final em = (out['error'] ?? out['msg'] ?? '截图失败').toString();
        if (em.contains('频繁') && attempt < 2) {
          await Future<void>.delayed(const Duration(milliseconds: 450));
          continue;
        }
        break;
      }
      if (out['ok'] != true) {
        final em = (out['error'] ?? out['msg'] ?? '截图失败').toString();
        final code = (em.contains('无障碍') || em.contains('未开启'))
            ? 'E06'
            : (em.contains('rect') ? 'E02' : 'E07');
        return ack('executed', 'fail', code, {'error': em});
      }
      int asInt(dynamic v, int fallback) =>
          v is num ? v.toInt() : fallback;
      final w = asInt(out['w'], 0);
      final h = asInt(out['h'], 0);
      final ox = asInt(out['x'], 0);
      final oy = asInt(out['y'], 0);
      final fullW = asInt(out['full_w'], w);
      final fullH = asInt(out['full_h'], h);
      final bytes = asInt(out['bytes'], 0);
      final path = (out['path'] ?? '').toString();
      if (fullW > 0 && fullH > 0) {
        _shotW = fullW;
        _shotH = fullH;
      }
      _lastShot = _ShotInfo(
        path: path,
        w: w,
        h: h,
        x: ox,
        y: oy,
        fullW: fullW,
        fullH: fullH,
        bytes: bytes,
        rect: rectStr,
        hash: snapNow?.hash,
        at: DateTime.now(),
      );
      return ack('executed', 'ok', 'E00', {
        'shot': path,
        'w': w,
        'h': h,
        'x': ox,
        'y': oy,
        'full_w': fullW,
        'full_h': fullH,
        'bytes': bytes,
        if (snapNow != null) 'seq': snapNow.seq,
        if (snapNow != null) 'hash': snapNow.hash,
        'verified': true,
      });
    }

    // ---- 页面绑定 at / hash ----
    final snap = _snapshot;
    if (snap == null) {
      return ack('parsed', 'fail', 'E02',
          {'error': '没有可用快照（无障碍未开启或读屏失败）'});
    }
    if (a.at != null && a.at != snap.seq) {
      return ack('parsed', 'fail', 'E09', {
        'error': 'at=${a.at} 与当前快照 seq=${snap.seq} 不一致，请按新快照重新决策',
      });
    }
    if (a.hash != null && a.hash != snap.hash) {
      return ack('parsed', 'fail', 'E09', {
        'error': 'hash="${a.hash}" 与当前快照 hash="${snap.hash}" 不一致，请按新快照重新决策',
      });
    }

    // ---- selector 解析 ----
    UiNode? node;
    int? px;
    int? py;
    final sel = a.selector;
    if (sel != null) {
      switch (sel.kind) {
        case SelectorKind.node:
          final n = snap.nodeById(sel.value);
          if (n == null) {
            return ack('parsed', 'fail', 'E02', {
              'error': '@${sel.value} 不在当前快照里（旧快照的节点引用已失效）',
            });
          }
          node = n;
          break;
        case SelectorKind.resource:
          final hits = snap.nodes
              .where((n) => snap.matchesRid(n, sel.value))
              .toList();
          if (hits.isEmpty) {
            return ack('parsed', 'fail', 'E02',
                {'error': '没有找到 resource-id=${sel.value} 的节点'});
          }
          if (hits.length > 1) {
            return ack('parsed', 'fail', 'E02', {
              'error': 'resource-id=${sel.value} 匹配到 ${hits.length} 个节点，不唯一',
            });
          }
          node = hits.first;
          break;
        case SelectorKind.exactText:
          final hits = snap.nodes
              .where((n) => n.text == sel.value || n.desc == sel.value)
              .toList();
          if (hits.isEmpty) {
            return ack('parsed', 'fail', 'E02',
                {'error': '屏幕上没有文字为「${sel.value}」的节点'});
          }
          if (hits.length > 1) {
            return ack('parsed', 'fail', 'E02', {
              'error': '文字「${sel.value}」匹配到 ${hits.length} 个节点，请更精确（用 @节点 或 #resource-id）',
            });
          }
          node = hits.first;
          break;
        case SelectorKind.regex:
          RegExp re;
          try {
            re = RegExp(sel.value);
          } catch (_) {
            return ack('parsed', 'fail', 'E01', {'error': '正则语法错误：${sel.value}'});
          }
          final hits = snap.nodes
              .where((n) =>
                  (n.text.isNotEmpty && re.hasMatch(n.text)) ||
                  (n.desc.isNotEmpty && re.hasMatch(n.desc)))
              .toList();
          if (hits.isEmpty) {
            return ack('parsed', 'fail', 'E02',
                {'error': '没有匹配正则 ${sel.value} 的节点'});
          }
          if (hits.length > 1) {
            return ack('parsed', 'fail', 'E02', {
              'error': '正则 ${sel.value} 匹配到 ${hits.length} 个节点，不唯一',
            });
          }
          node = hits.first;
          break;
        case SelectorKind.coords:
          px = sel.x;
          py = sel.y;
          if (px == null || py == null) {
            return ack('parsed', 'fail', 'E01', {'error': '坐标不完整'});
          }
          if (snap.width > 0 &&
              snap.height > 0 &&
              !_inScreen(snap, px, py)) {
            return ack('parsed', 'fail', 'E02', {
              'error': '坐标 ($px,$py) 超出屏幕 ${snap.width}x${snap.height}',
            });
          }
          break;
      }
      if (node != null) {
        if (!node.enabled) {
          return ack('parsed', 'fail', 'E02',
              {'error': '节点 @${node.id} 处于禁用状态'});
        }
        px = node.cx;
        py = node.cy;
      }
    }

    // swipe 坐标越界校验
    if (a.verb == 'swipe' && snap.width > 0 && snap.height > 0) {
      for (final p in [(a.fromX!, a.fromY!), (a.toX!, a.toY!)]) {
        if (!_inScreen(snap, p.$1, p.$2)) {
          return ack('parsed', 'fail', 'E02', {
            'error': 'swipe 坐标 (${p.$1},${p.$2}) 超出屏幕 ${snap.width}x${snap.height}',
          });
        }
      }
    }
    if (a.verb == 'scroll' && node == null) {
      return ack('parsed', 'fail', 'E01', {'error': 'scroll 需要指定控件选择器'});
    }

    // ---- 本机安全评估 ----
    final safety = SafetyEngine.evaluate(
      a,
      pkg: snap.pkg,
      targetText: node?.searchText ?? '',
      autoApproveAll: autoApproveAll,
    );
    if (safety.isBlock) {
      return ack('authorized', 'blocked', 'E04', {'safety': safety.toJson()});
    }
    var needConfirm = safety.isRequireUser;
    if (policyDecide != null) {
      const phoneVerbs = {'tap', 'press', 'swipe', 'scroll', 'type', 'key', 'open'};
      const readonlyVerbs = {'shot', 'screenshot', 'wait', 'snapshot', 'find', 'ask', 'remember', 'ddz'};
      final isPhoneVerb = phoneVerbs.contains(a.verb);
      final readonlyVerb = readonlyVerbs.contains(a.verb);
      final pd = policyDecide!(
        a.verb,
        isPhoneVerb,
        readonlyVerb,
        safety.level,
        safety.isAllow,
      );
      if (pd == 'deny') {
        return ack('authorized', 'cancelled', 'E12', {
          'error': '当前对话权限为「仅可查看」，不允许执行 ${a.verb}（可在对话首页「这次对话的权限」里调整）',
          'safety': safety.toJson(),
        });
      }
      if (pd == 'allow') {
        needConfirm = false;
      } else if (pd == 'ask') {
        needConfirm = true;
      }
    }
    if (needConfirm) {
      final okConfirm = confirm != null ? await confirm!(a, safety) : false;
      if (!okConfirm) {
        return ack('authorized', 'cancelled', 'E11', {'safety': safety.toJson()});
      }
    }
    // 确认/等待可能耗时，这里再校验一次 TTL
    if (!isLocalOnly && remainMs() < 100) {
      return ack('authorized', 'expired', 'E03', {
        'remain_ms': remainMs(),
        'ttl': a.effectiveTtl,
      });
    }

    // 页面绑定（执行前复查）：仅在显式传了 at / hash，或操作 @nX 快照节点引用时，才要求节点树 hash 完全一致。
    // 纯屏幕坐标 tap (x,y)、key BACK、open 等实时动作不做 hash 拦截——
    // 游戏/自绘界面的节点树在模型思考的几秒里很容易抖动（动画、按钮倒计时、角标变化），
    // 一律按 hash 拦成 E09 会导致 key BACK 和 tap 根本发不出去、任务卡死。
    final strictBind = a.at != null ||
        a.hash != null ||
        (a.selector != null && a.selector!.kind == SelectorKind.node);
    if (strictBind && !await _liveHashMatches(snap)) {
      return ack('authorized', 'fail', 'E09', {
        'error': '执行前检测到页面已变化（hash 与快照不一致），请重新感知后再决策',
      });
    }

    // ---- 派发执行（限速 + 原生调用）----
    Future<Map<String, dynamic>> callNative(
        String method, Map<String, dynamic>? args) async {
      final raw = await PhoneControl.call(method, args);
      try {
        final m = jsonDecode(raw);
        if (m is Map) return Map<String, dynamic>.from(m);
      } catch (_) {
        // 不是 JSON 就按原始字符串处理
      }
      return {'ok': false, 'error': raw};
    }

    const uiVerbs = {'tap', 'press', 'swipe', 'scroll', 'type', 'key', 'open'};
    if (uiVerbs.contains(a.verb)) {
      await _pace();
    }

    Map<String, dynamic> out = const {};
    if (guardAction != null) {
      try {
        final blocked = await guardAction!(a);
        if (blocked != null) {
          return ack('executed', 'fail', (blocked['code'] ?? 'E07').toString(), blocked);
        }
      } catch (_) {
        // 守卫自身异常不阻断正常执行
      }
    }
    if (shouldStop?.call() == true) return ack('dispatched', 'cancelled', 'E11');
    switch (a.verb) {
      case 'tap':
        // 只有幂等、无副作用的 tap 允许按 retry=N 自动重试
        final attempts = 1 + (a.retry ?? 0).clamp(0, 3);
        for (var k = 0; k < attempts; k++) {
          if (shouldStop?.call() == true) return ack('dispatched', 'cancelled', 'E11');
          out = await callNative('tap', {'x': px, 'y': py});
          if (out['ok'] == true) break;
          if (k < attempts - 1) {
            await Future<void>.delayed(const Duration(milliseconds: 200));
          }
        }
        break;
      case 'press':
        out = await callNative('press', {
          'x': px,
          'y': py,
          'duration_ms': a.dur ?? 600,
        });
        break;
      case 'swipe':
        out = await callNative('swipe', {
          'x1': a.fromX,
          'y1': a.fromY,
          'x2': a.toX,
          'y2': a.toY,
          'duration_ms': a.dur ?? 300,
        });
        break;
      case 'scroll':
        final n = node!;
        final w = (n.right - n.left).abs();
        final h = (n.bottom - n.top).abs();
        final dir = a.dir ?? 'down';
        final dv = (dir == 'up' || dir == 'down') ? h : w;
        final step = (a.step ?? (dv * 0.6).round()).toDouble();
        final cx = n.cx.toDouble();
        final cy = n.cy.toDouble();
        double x1, y1, x2, y2;
        switch (dir) {
          case 'up':
            x1 = cx;
            y1 = cy + step / 2;
            x2 = cx;
            y2 = cy - step / 2;
            break;
          case 'down':
            x1 = cx;
            y1 = cy - step / 2;
            x2 = cx;
            y2 = cy + step / 2;
            break;
          case 'left':
            x1 = cx + step / 2;
            y1 = cy;
            x2 = cx - step / 2;
            y2 = cy;
            break;
          default: // right
            x1 = cx - step / 2;
            y1 = cy;
            x2 = cx + step / 2;
            y2 = cy;
        }
        out = await callNative('swipe', {
          'x1': x1,
          'y1': y1,
          'x2': x2,
          'y2': y2,
          'duration_ms': 300,
        });
        break;
      case 'type':
        out = await callNative('inputText', {'text': a.text ?? ''});
        if (out['ok'] == true && a.then != null) {
          final k = await callNative('keyEvent', {'name': a.then});
          if (k['ok'] != true) out = k;
        }
        break;
      case 'key':
        out = await callNative('keyEvent', {'name': a.keyName});
        break;
      case 'open':
        out = await PhoneControl.openVerified(a.text ?? '', stopped: shouldStop);
        if (shouldStop?.call() == true) return ack('verify', 'cancelled', 'E11');
        if (out['verified'] == true) return ack('verify', 'ok', 'E00', out);
        if (out['dispatched'] == true) return ack('verify', 'fail', 'E13', out);
        break;
      case 'ask':
        final answered = ask != null ? await ask!(a.text ?? '', a.effectiveTtl) : false;
        if (!answered) {
          return ack('authorized', 'cancelled', 'E11', {'question': a.text});
        }
        return ack('verify', 'ok', 'E00', {'answered': true});
      default:
        return ack('parsed', 'fail', 'E01', {'error': '不支持的动作 ${a.verb}'});
    }

    if (out['ok'] != true) {
      final em = (out['error'] ?? out['msg'] ?? '执行失败').toString();
      final code = (em.contains('无障碍') || em.contains('未开启'))
          ? 'E06'
          : 'E07';
      return ack('executed', 'fail', code, {'error': em, 'native': out});
    }

    // ---- 验证 ----
    if (a.expect != null) {
      await Future<void>.delayed(const Duration(milliseconds: 350));
      final verified = await _pageContains(a.expect!);
      if (!verified) {
        return ack('verify', 'fail', 'E13', {
          'error': '底层动作已执行，但页面上没找到 expect="${a.expect}"',
          'verified': false,
        });
      }
      return ack('verify', 'ok', 'E00', {'verified': true});
    }
    // 没写 expect：底层调用成功 ≠ 任务成功，只报告「已执行」
    return ack('executed', 'ok', 'E00', {
      if (out['method'] != null) 'method': out['method'],
      if (out['matched'] != null) 'matched': out['matched'],
      'verified': false,
    });
  }

  /// 执行前复查页面是否仍与快照一致（规范 5.2）。本 App 自身页面除外：
  /// 对话气泡 / 流式输出的变化不算「页面变了」，否则 DSL 模式下永远 E09。
  Future<bool> _liveHashMatches(UiSnapshot snap) async {
    if (snap.pkg == 'com.pocketagent.pocket_agent') return true;
    // 无障碍服务瞬时重绑时 dump 会失败：重试几次，别把它误判成「页面变了」
    for (var attempt = 0; attempt < 6; attempt++) {
      try {
        final res = await PhoneControl.call('dump');
        final j = jsonDecode(res);
        if (j is! Map || j['ok'] != true) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
          continue;
        }
        final live = UiSnapshot.fromDump(Map<String, dynamic>.from(j), snap.seq);
        return live.pkg == snap.pkg && live.hash == snap.hash;
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    }
    return false;
  }

  /// 坐标是否在屏幕内。无障碍 dump 的 w/h 在横竖屏切换（Unity 游戏横屏）时
  /// 偶尔滞后：同时接受宽高互换的矩形，以及最近一次截图拿到的真实屏幕尺寸。
  bool _inScreen(UiSnapshot snap, int x, int y) {
    bool inside(int w, int h) => x >= 0 && y >= 0 && x < w && y < h;
    if (snap.width <= 0 || snap.height <= 0) return x >= 0 && y >= 0;
    if (inside(snap.width, snap.height)) return true;
    if (inside(snap.height, snap.width)) return true;
    final sw = _shotW;
    final sh = _shotH;
    if (sw != null && sh != null && inside(sw, sh)) return true;
    return false;
  }

  /// 同一设备同一时间只执行一个 UI 手势：相邻动作间隔 ≥ 120ms
  Future<void> _pace() async {
    final last = _lastUiActionAt;
    if (last != null) {
      final wait = 120 - DateTime.now().difference(last).inMilliseconds;
      if (wait > 0) await Future<void>.delayed(Duration(milliseconds: wait));
    }
    _lastUiActionAt = DateTime.now();
  }

  /// 读一次屏，检查页面上是否有包含 [expect] 的文本（验证点，不发布新快照）
  Future<bool> _pageContains(String expect) async {
    try {
      final res = await PhoneControl.call('dump');
      final j = jsonDecode(res);
      if (j is! Map || j['ok'] != true) return false;
      for (final e in (j['nodes'] ?? const []) as List) {
        if (e is Map) {
          final t = '${e['text'] ?? ''} ${e['desc'] ?? ''}';
          if (t.contains(expect)) return true;
        }
      }
      return false;
    } catch (_) {
      return false;
    }
  }
}

/// 最近一张截图的信息（用于重复 shot 的复用判断与坐标映射）
class _ShotInfo {
  final String path;

  /// 图片尺寸
  final int w;
  final int h;

  /// 图片左上角在屏幕上的位置（全屏截图时为 0,0）
  final int x;
  final int y;

  /// 完整屏幕尺寸
  final int fullW;
  final int fullH;
  final int bytes;

  /// 裁剪参数（"x1,y1,x2,y2"；全屏为 null）
  final String? rect;
  final String? hash;

  /// 截图拍摄时间（用于判断能否复用）
  final DateTime at;

  const _ShotInfo({
    required this.path,
    required this.w,
    required this.h,
    required this.x,
    required this.y,
    required this.fullW,
    required this.fullH,
    required this.bytes,
    required this.rect,
    required this.hash,
    required this.at,
  });
}