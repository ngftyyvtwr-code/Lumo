import 'dart:async';
import 'dart:convert';

import 'phone_control.dart';

/// WorkBuddy 界面驱动（外脑通道）：用 PocketAgent 的无障碍能力驱动
/// com.tencent.workbuddy.app 的输入框与发送按钮，轮询读取回复文本。
/// 不调用 WorkBuddy 的任何 API，也不替代主循环的 function calling。
///
/// 设计要点：
/// - 所有节点匹配均按文本/desc/类名/位置语义查找，不写死屏幕坐标（点击只用节点 bounds 中心）。
/// - invoker / delay / a11yChecker 可注入，便于用模拟节点 dump 做单测。
/// - 长回复通过点「复制」读剪贴板获取完整文本，读取后还原用户原剪贴板。
/// - 结束或失败默认切回 PocketAgent 前台（returnToCaller），方便回退 DeepSeek 或展示结果。

typedef WbInvoker = Future<String> Function(String method, [Map<String, dynamic>? args]);
typedef WbLogger = void Function(String message);

class WbNode {
  final int index;
  final String text;
  final String desc;
  final String cls;
  final String rid;
  final bool clickable;
  final bool editable;
  final bool enabled;
  final List<int> bounds; // [left, top, right, bottom]

  const WbNode({
    this.index = 0,
    this.text = '',
    this.desc = '',
    this.cls = '',
    this.rid = '',
    this.clickable = false,
    this.editable = false,
    this.enabled = true,
    this.bounds = const [0, 0, 0, 0],
  });

  factory WbNode.fromMap(Map<String, dynamic> m) {
    final b = (m['bounds'] is List)
        ? (m['bounds'] as List).whereType<num>().map((e) => e.toInt()).toList()
        : const <int>[0, 0, 0, 0];
    return WbNode(
      index: (m['i'] as num?)?.toInt() ?? 0,
      text: (m['text'] ?? '').toString().trim(),
      desc: (m['desc'] ?? '').toString().trim(),
      cls: (m['cls'] ?? '').toString().trim(),
      rid: (m['rid'] ?? '').toString().trim(),
      clickable: m['clickable'] == true,
      editable: m['editable'] == true,
      enabled: m['enabled'] != false,
      bounds: b.length == 4 ? b : const [0, 0, 0, 0],
    );
  }

  int get left => bounds[0];
  int get top => bounds[1];
  int get right => bounds[2];
  int get bottom => bounds[3];
  int get cx => (left + right) ~/ 2;
  int get cy => (top + bottom) ~/ 2;
  int get width => right - left;
  int get height => bottom - top;

  /// 主显示标签：content-desc 优先（WorkBuddy 按钮文字多在 desc），空则取 text
  String get primaryLabel => desc.isNotEmpty ? desc : text;

  bool get isEditTextLike {
    final c = cls.toLowerCase();
    return editable || c == 'edittext' || c.endsWith('edittext');
  }
}

class WbSnapshot {
  final bool ok;
  final String error;
  final String pkg;
  final int w;
  final int h;
  final bool truncated;
  final List<WbNode> nodes;

  const WbSnapshot({
    required this.ok,
    this.error = '',
    this.pkg = '',
    this.w = 1080,
    this.h = 2400,
    this.truncated = false,
    this.nodes = const <WbNode>[],
  });

  factory WbSnapshot.fromDumpString(String raw) {
    try {
      final d = jsonDecode(raw);
      if (d is Map) {
        final m = Map<String, dynamic>.from(d);
        final list = (m['nodes'] is List) ? m['nodes'] as List : const [];
        return WbSnapshot(
          ok: m['ok'] == true,
          error: (m['error'] ?? '').toString(),
          pkg: (m['package'] ?? '').toString(),
          w: (m['w'] as num?)?.toInt() ?? 1080,
          h: (m['h'] as num?)?.toInt() ?? 2400,
          truncated: m['truncated'] == true,
          nodes: list
              .whereType<Map>()
              .map((e) => WbNode.fromMap(Map<String, dynamic>.from(e)))
              .toList(),
        );
      }
    } catch (_) {
      // fallthrough
    }
    return WbSnapshot(ok: false, error: raw.length > 120 ? raw.substring(0, 120) : raw);
  }
}

class WorkBuddyResult {
  final bool ok;
  final String reply;
  final String error;
  final bool viaCopy;
  final int elapsedMs;
  final List<String> logs;
  final Map<String, dynamic> diagnostics;

  const WorkBuddyResult({
    required this.ok,
    this.reply = '',
    this.error = '',
    this.viaCopy = false,
    this.elapsedMs = 0,
    this.logs = const <String>[],
    this.diagnostics = const <String, dynamic>{},
  });

  Map<String, dynamic> toJson() => {
        'ok': ok,
        if (reply.isNotEmpty) 'reply': reply,
        if (error.isNotEmpty) 'error': error,
        'viaCopy': viaCopy,
        'elapsedMs': elapsedMs,
        if (diagnostics.isNotEmpty) 'diagnostics': diagnostics,
      };
}

class WorkBuddyUiClient {
  static const String packageName = 'com.tencent.workbuddy.app';
  static const String callerPackageName = 'com.pocketagent.pocket_agent';

  final WbInvoker _invoke;
  final Future<void> Function(Duration) _delay;
  final Future<bool> Function() _checkAccessibility;
  final WbLogger? _onLog;

  WorkBuddyUiClient({
    WbInvoker? invoker,
    Future<void> Function(Duration)? delay,
    Future<bool> Function()? accessibilityChecker,
    WbLogger? onLog,
  })  : _invoke = invoker ?? ((m, [a]) => PhoneControl.call(m, a)),
        _delay = delay ?? Future<void>.delayed,
        _checkAccessibility = accessibilityChecker ??
            (invoker != null
                ? (() async => true)
                : (() async {
                    try {
                      final st = await PhoneControl.status();
                      return st.ready;
                    } catch (_) {
                      return false;
                    }
                  })),
        _onLog = onLog;

  // ================= 纯函数：节点识别与回复提取（可单测） =================

  static String norm(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();

  static String labelOf(WbNode n) => n.primaryLabel;

  static bool isInPackage(WbSnapshot s) => s.ok && s.pkg == packageName;

  /// WorkBuddy 首页特征：「语音输入」「添加附件」+ 输入框，或底部「任务 / 定时任务」栏
  static bool isHomeScreen(WbSnapshot s) {
    if (!isInPackage(s)) return false;
    final labels = s.nodes.map((e) => norm(labelOf(e))).toSet();
    final hasVoice = labels.contains('语音输入');
    final hasAttach = labels.contains('添加附件');
    final hasBottomNav = labels.contains('定时任务') && labels.contains('任务');
    final homeEt = s.nodes.any((n) =>
        n.isEditTextLike && n.bottom > (s.h * 0.65).round());
    return (hasVoice && hasAttach) || (hasBottomNav && homeEt) || (hasVoice && homeEt);
  }

  static bool _isNeverTouch(String label) {
    final l = norm(label);
    if (l.isEmpty) return false;
    const badWords = ['充值', '开通', '购买', '支付', '会员', '领积分', '领取每日积分', '去开启', '允许'];
    for (final w in badWords) {
      if (l.contains(w)) return true;
    }
    return false;
  }

  /// 活动/引导弹窗关闭 X（保守匹配，绝不点领取/充值/允许）
  static WbNode? findPopupCloseButton(WbSnapshot s) {
    for (final n in s.nodes) {
      if (!n.clickable || !n.enabled) continue;
      final l = norm(labelOf(n));
      if (l.isEmpty || _isNeverTouch(l)) continue;
      final isCloseLabel = l == '关闭' ||
          l == '×' ||
          l == '✕' ||
          l == 'X' ||
          l == 'x' ||
          l == 'close' ||
          l.toLowerCase() == 'close' ||
          l.toLowerCase().contains('close');
      if (!isCloseLabel) continue;
      // 弹窗 X 一般是小尺寸图标按钮
      if (n.width <= 240 && n.height <= 240 && n.width >= 20 && n.cy < (s.h * 0.88).round()) {
        return n;
      }
    }
    return null;
  }

  /// 底部/输入态输入框：取屏幕中下部最靠下的 EditText（避开顶部搜索框）
  static WbNode? findInputBox(WbSnapshot s) {
    final cands = s.nodes.where((n) => n.isEditTextLike && n.enabled && n.width > 80).toList();
    if (cands.isEmpty) return null;
    cands.sort((a, b) {
      final ca = a.cy > (s.h * 0.4).round() ? 0 : 1;
      final cb = b.cy > (s.h * 0.4).round() ? 0 : 1;
      if (ca != cb) return ca.compareTo(cb);
      return b.cy.compareTo(a.cy);
    });
    return cands.first;
  }

  /// 发送按钮：优先精确匹配 content-desc「发送消息」，其次「发送」
  static WbNode? findSendButton(WbSnapshot s) {
    WbNode? fallback;
    for (final n in s.nodes) {
      final d = norm(n.desc);
      final t = norm(n.text);
      final l = norm(labelOf(n));
      if (_isNeverTouch(l)) continue;
      if ((d == '发送消息' || t == '发送消息') && (n.clickable || n.enabled)) {
        return n;
      }
      if (l == '发送' && n.clickable && n.cy > (s.h * 0.3).round() && fallback == null) {
        fallback = n;
      }
    }
    return fallback;
  }

  /// 生成中的「停止生成 / 停止」按钮
  static WbNode? findStopGeneratingButton(WbSnapshot s) {
    const stopLabels = {'停止生成', '停止回答', '停止响应', '停止', '中断生成', '停止任务', 'Stop', 'stop'};
    for (final n in s.nodes) {
      if (!n.clickable) continue;
      final l = norm(labelOf(n));
      if (stopLabels.contains(l) && n.cy > (s.h * 0.3).round() && n.cy < (s.h * 0.95).round()) {
        // 排除「定时任务」底部 tab 等干扰（stopLabels 已精确，无需模糊匹配）
        return n;
      }
    }
    return null;
  }

  static const Set<String> _chromeLabels = {
    '任务',
    '定时任务',
    '发现',
    '我的',
    '语音输入',
    '添加附件',
    '发送消息',
    '发送',
    '快速',
    '思考',
    '云电脑',
    '复制',
    '分享',
    '转发',
    '赞',
    '踩',
    '点赞',
    '点踩',
    '朗读',
    '播放',
    '已完成',
    '正在思考',
    '思考中',
    '重新生成',
    '新建任务',
    '最近',
    '返回',
    '关闭',
    '停止',
    '停止生成',
    '停止回答',
    '专家模式',
    '自动',
    '技能',
    '更多',
  };

  static bool _isTimeOrStatusLine(String l) {
    if (l.startsWith('已完成') || l.startsWith('正在思考') || l.startsWith('思考完成') || l.startsWith('已思考')) return true;
    if (RegExp(r'^\d{1,2}:\d{2}$').hasMatch(l)) return true;
    if (RegExp(r'^(刚刚|\d+\s*(分钟|小时)前|今天.*|昨天.*)$').hasMatch(l) && l.length <= 16) return true;
    if (RegExp(r'^(正在思考|思考中|正在生成|生成中|WorkBuddy 正在|已思考.*)$').hasMatch(l) && l.length <= 24) return true;
    return false;
  }

  /// 输入框顶部 y：若输入态输入框上移（例如 y≈1265），回复区在输入框上方
  static int replyAreaBottom(WbSnapshot s) {
    final ib = findInputBox(s);
    if (ib != null && ib.top > 220) {
      final limit = (ib.top - 12).clamp(300, s.h - 120);
      // 输入框若在屏幕顶部（搜索框/顶栏搜索），不作为回复区下界
      if (limit >= s.h * 0.35) return limit;
    }
    return s.h - 200;
  }

  static const Set<String> _toolbarLabels = {'复制', '赞', '点赞', '踩', '点踩', '朗读'};

  static bool _isOnScreenHoriz(WbNode n, int w) =>
      n.width > 0 && n.height > 0 && n.right > 0 && n.left < w && n.cx < w;

  /// 本轮用户 prompt 气泡的底部 y：取与 prompt 匹配的最低非输入框、非工具栏节点
  static double promptAnchorBottom(WbSnapshot s, String prompt) {
    final pNorm = norm(prompt);
    final bottomLimit = replyAreaBottom(s);
    var best = 185.0;
    if (pNorm.isEmpty) return best;
    final minChunk = pNorm.length < 6 ? pNorm.length : 6;
    for (final n in s.nodes) {
      if (n.isEditTextLike || !_isOnScreenHoriz(n, s.w)) continue;
      if (n.top < 175 || n.cy >= bottomLimit) continue;
      final l = norm(n.text.isNotEmpty ? n.text : n.desc);
      if (l.length < minChunk) continue;
      if (_chromeLabels.contains(l) || _isTimeOrStatusLine(l)) continue;
      if (pNorm.contains(l) || l == pNorm) {
        if (n.bottom > best) best = n.bottom.toDouble();
      }
    }
    return best;
  }

  /// 从节点树粗提取「本轮 prompt 下方」的助手回复（剪贴板复制不可用时兜底）。
  /// 边界规则：只收屏幕横向范围内的正文；遇到复制/赞/朗读图标行即停止（其后是侧栏/推荐项）。
  static String extractReplyFromNodes(WbSnapshot s, String prompt) {
    final pNorm = norm(prompt);
    final bottomLimit = replyAreaBottom(s);
    final anchorBottom = promptAnchorBottom(s, prompt);
    final out = <String>[];
    String? lastAdded;

    for (final n in s.nodes) {
      if (n.isEditTextLike || !_isOnScreenHoriz(n, s.w)) continue;
      if (n.cy <= anchorBottom + 4 || n.cy >= bottomLimit) continue;
      var l = n.text.isNotEmpty ? norm(n.text) : norm(n.desc);
      if (l.isEmpty) continue;
      if (_toolbarLabels.contains(l)) {
        if (out.isNotEmpty) break;
        continue;
      }
      if (_chromeLabels.contains(l) || _isNeverTouch(l)) continue;
      if (_isTimeOrStatusLine(l)) continue;
      if (n.clickable && n.width <= 110 && n.height <= 110 && l.length <= 4) continue;
      if (pNorm.isNotEmpty && l == pNorm) continue;
      if (pNorm.length >= 4 && n.left > (s.w * 0.32).round() && pNorm.contains(l)) continue;
      if (lastAdded == l) continue;
      out.add(l);
      lastAdded = l;
    }
    return out.join('\n').trim();
  }

  /// 本轮回复下方完成信号：出现「复制」图标 desc 或「已完成」状态头
  static bool hasCompletionActions(WbSnapshot s, [String prompt = '']) {
    final bottomLimit = replyAreaBottom(s);
    final minTop = prompt.isEmpty ? 180.0 : promptAnchorBottom(s, prompt);
    for (final n in s.nodes) {
      if (!_isOnScreenHoriz(n, s.w)) continue;
      if (n.cy <= minTop + 4 || n.cy >= bottomLimit + 40) continue;
      final l = norm(labelOf(n));
      if (l == '复制') return true;
      if (l.startsWith('已完成')) return true;
    }
    return false;
  }

  /// 本轮最新一条回复对应的「复制」按钮（不强制 clickable，tap 走中心坐标手势）
  static WbNode? findCopyButton(WbSnapshot s, [String prompt = '']) {
    final bottomLimit = replyAreaBottom(s);
    final minTop = prompt.isEmpty ? 160.0 : promptAnchorBottom(s, prompt);
    WbNode? best;
    for (final n in s.nodes) {
      if (!_isOnScreenHoriz(n, s.w) || n.cy <= minTop) continue;
      final l = norm(labelOf(n));
      if (l == '复制' && n.cy < bottomLimit + 60) {
        if (best == null || n.cy > best.cy) best = n;
      }
    }
    if (best != null) return best;

    // 纯图标无语义 desc 兜底：用同一行「赞」与「踩」的中心距向左推一个图标位
    WbNode? zan, cai;
    for (final n in s.nodes) {
      if (!_isOnScreenHoriz(n, s.w) || n.cy <= minTop || n.cy >= bottomLimit + 60) continue;
      final l = norm(labelOf(n));
      if (l == '赞' || l == '点赞') zan ??= n;
      if (l == '踩' || l == '点踩') cai ??= n;
    }
    if (zan != null && cai != null && (cai.cx - zan.cx).abs() > 40) {
      final step = cai.cx - zan.cx;
      final cx = zan.cx - step;
      if (cx > 20) {
        return WbNode(
          text: '',
          desc: '复制(推算)',
          bounds: [cx - 36, zan.top, cx + 36, zan.bottom],
        );
      }
    }
    return null;
  }

  // ================= 带 IO 的完整驱动流程 =================

  Future<WbSnapshot> _dump({int maxText = 2000, int maxNodes = 500}) async {
    final raw = await _invoke('dump', {'maxText': maxText, 'maxNodes': maxNodes});
    return WbSnapshot.fromDumpString(raw);
  }

  Future<bool> _tapNode(WbNode n, String desc) async {
    _log('点击$desc @(${n.cx},${n.cy})');
    final raw = await _invoke('tap', {'x': n.cx, 'y': n.cy});
    final d = jsonDecode(raw);
    return d is Map && d['ok'] == true;
  }

  void _log(String m) {
    _onLog?.call(m);
  }

  /// 核心入口：向 WorkBuddy App 发送 [prompt] 并等待读取回复。
  /// 失败/超时也会自动尝试把 PocketAgent 切回前台（returnToCaller=true 时）。
  Future<WorkBuddyResult> ask(
    String prompt, {
    Duration timeout = const Duration(seconds: 120),
    bool returnToCaller = true,
    bool preferCopyFullText = true,
    String callerPackage = callerPackageName,
    bool Function()? isCancelled,
  }) async {
    final sw = Stopwatch()..start();
    final logs = <String>[];
    void logLine(String m) {
      logs.add(m);
      _log(m);
    }

    bool cancelled() {
      try {
        return isCancelled?.call() == true;
      } catch (_) {
        return false;
      }
    }

    var effectiveCaller = callerPackage;

    Future<WorkBuddyResult> finish(WorkBuddyResult r) async {
      sw.stop();
      if (returnToCaller) {
        try {
          await _invoke('openApp', {'app': effectiveCaller, 'noReset': true});
        } catch (_) {
          // 忽略切回失败
        }
      }
      return WorkBuddyResult(
        ok: r.ok,
        reply: r.reply,
        error: r.error,
        viaCopy: r.viaCopy,
        elapsedMs: sw.elapsedMilliseconds,
        logs: logs,
        diagnostics: r.diagnostics,
      );
    }

    final cleanPrompt = prompt.trim();
    if (cleanPrompt.isEmpty) {
      return await finish(const WorkBuddyResult(ok: false, error: '发送给 WorkBuddy 的内容为空'));
    }

    try {
      final a11yOk = await _checkAccessibility();
      if (!a11yOk) {
        return await finish(const WorkBuddyResult(
          ok: false,
          error: '无障碍服务未连接或已关闭（请到系统无障碍设置重新开启「Lumo · 屏幕操作」）',
        ));
      }

      // 1) 打开 WorkBuddy 并等待进入其包名页面
      // 先记录调用前用户真正所在的前台应用（如豆包/浏览器/学习通），问完切回它而不是一刀切回Lumo
      try {
        final fg = await PhoneControl.foregroundAppInfo();
        final cur = (fg['current'] ?? '').toString().trim();
        final lastExt = (fg['lastExternalPkg'] ?? '').toString().trim();
        if (cur.isNotEmpty && cur != packageName) {
          effectiveCaller = cur;
        } else if (lastExt.isNotEmpty) {
          effectiveCaller = lastExt;
        }
        if (effectiveCaller != callerPackage) {
          logLine('问完后将切回调用前的前台应用：$effectiveCaller');
        }
      } catch (_) {}
      logLine('打开 WorkBuddy（$packageName）');
      var openRaw = await _invoke('openApp', {'app': packageName, 'noReset': true});
      var openJson = _tryDecode(openRaw);
      if (openJson['ok'] != true) {
        await _delay(const Duration(milliseconds: 800));
        openRaw = await _invoke('openApp', {'app': packageName, 'noReset': true});
        openJson = _tryDecode(openRaw);
        if (openJson['ok'] != true) {
          return await finish(WorkBuddyResult(
            ok: false,
            error: '无法打开 WorkBuddy：${openJson['error'] ?? openRaw}',
          ));
        }
      }

      WbSnapshot snap = const WbSnapshot(ok: false);
      var inPackage = false;
      for (var i = 0; i < 10; i++) {
        await _delay(Duration(milliseconds: i == 0 ? 1500 : 800));
        snap = await _dump(maxText: 800, maxNodes: 300);
        if (isInPackage(snap)) {
          inPackage = true;
          break;
        }
      }
      if (!inPackage) {
        return await finish(WorkBuddyResult(
          ok: false,
          error: 'WorkBuddy 未能在前台打开（当前界面包名：${snap.pkg.isEmpty ? "未知" : snap.pkg}）',
        ));
      }

      // 2) 关活动弹窗（最多 3 轮，只点明确关闭 X）
      for (var round = 0; round < 3; round++) {
        final closeBtn = findPopupCloseButton(snap);
        if (closeBtn == null) break;
        logLine('发现弹窗关闭按钮，先关闭');
        if (!await _tapNode(closeBtn, '弹窗关闭')) break;
        await _delay(const Duration(milliseconds: 900));
        snap = await _dump(maxText: 800, maxNodes: 300);
        if (!isInPackage(snap)) {
          await _delay(const Duration(milliseconds: 600));
          snap = await _dump(maxText: 800, maxNodes: 300);
          if (!isInPackage(snap)) {
            return await finish(const WorkBuddyResult(ok: false, error: '关闭弹窗后离开了 WorkBuddy 界面'));
          }
        }
      }

      // 若被侧栏/详情子页挡住（不在主输入界面且无输入框），先 BACK 一次回主界面
      var inputBox = findInputBox(snap);
      if (inputBox == null && !isHomeScreen(snap)) {
        logLine('未在当前页找到输入框，尝试返回 WorkBuddy 主页');
        await _invoke('globalAction', {'action': 'back'});
        await _delay(const Duration(milliseconds: 900));
        snap = await _dump(maxText: 800, maxNodes: 300);
        inputBox = findInputBox(snap);
      }
      if (inputBox == null) {
        return await finish(const WorkBuddyResult(ok: false, error: '在 WorkBuddy 首页/对话页未找到输入框'));
      }

      // 3) 点击输入框进入输入态
      if (!await _tapNode(inputBox, '输入框')) {
        return await finish(const WorkBuddyResult(ok: false, error: '点击 WorkBuddy 输入框失败'));
      }
      await _delay(const Duration(milliseconds: 800));
      snap = await _dump(maxText: 1000, maxNodes: 350);
      if (!isInPackage(snap)) {
        return await finish(const WorkBuddyResult(ok: false, error: '点击输入框后未停留在 WorkBuddy'));
      }

      // 4) 输入文本（无障碍 ACTION_SET_TEXT 支持中文），并校验已写入
      logLine('向输入框写入指令（${cleanPrompt.length} 字）');
      var inputRaw = await _invoke('inputText', {'text': cleanPrompt});
      var inputOk = _tryDecode(inputRaw)['ok'] == true;
      await _delay(const Duration(milliseconds: 500));
      snap = await _dump(maxText: 1200, maxNodes: 350);

      String readEtText() {
        final n = findInputBox(snap);
        if (n == null) return '';
        return n.text.isNotEmpty ? n.text : n.desc;
      }

      var curEt = readEtText();
      if (!inputOk || curEt.trim().isEmpty) {
        logLine('首次输入校验未通过，重新聚焦并重试一次');
        final ib2 = findInputBox(snap);
        if (ib2 != null) {
          await _tapNode(ib2, '输入框重试');
          await _delay(const Duration(milliseconds: 500));
        }
        inputRaw = await _invoke('inputText', {'text': cleanPrompt});
        inputOk = _tryDecode(inputRaw)['ok'] == true;
        await _delay(const Duration(milliseconds: 500));
        snap = await _dump(maxText: 1200, maxNodes: 350);
        curEt = readEtText();
      }
      if (!inputOk && curEt.trim().isEmpty) {
        return await finish(WorkBuddyResult(
          ok: false,
          error: '向 WorkBuddy 输入框写入文本失败：${_tryDecode(inputRaw)['error'] ?? inputRaw}',
        ));
      }

      // 5) 找「发送消息」按钮点击发送
      var sendBtn = findSendButton(snap);
      if (sendBtn == null) {
        await _delay(const Duration(milliseconds: 600));
        snap = await _dump(maxText: 1000, maxNodes: 350);
        sendBtn = findSendButton(snap);
      }
      if (sendBtn == null) {
        return await finish(const WorkBuddyResult(
          ok: false,
          error: '输入完成后未找到「发送消息」按钮（WorkBuddy 界面可能已改版）',
        ));
      }
      final promptSignatureBefore = norm(curEt);
      if (!await _tapNode(sendBtn, '发送消息')) {
        return await finish(const WorkBuddyResult(ok: false, error: '点击「发送消息」按钮失败'));
      }

      // 6) 确认消息已发出（输入框清空 / 出现停止按钮 / 回复区开始变化）
      var sentConfirmed = false;
      for (var i = 0; i < 12; i++) {
        await _delay(const Duration(milliseconds: 700));
        snap = await _dump(maxText: 1500, maxNodes: 450);
        if (!isInPackage(snap)) {
          // 切后台或跳转时允许下一轮再观察，不立即判死
          continue;
        }
        final etNow = norm(readEtTextOf(snap));
        final stopBtn = findStopGeneratingButton(snap);
        final partial = extractReplyFromNodes(snap, cleanPrompt);
        if (stopBtn != null ||
            (promptSignatureBefore.isNotEmpty && etNow != promptSignatureBefore) ||
            partial.isNotEmpty) {
          sentConfirmed = true;
          break;
        }
      }
      if (!sentConfirmed) {
        // 即使没捕获到强发送信号，也进入回复轮询再确认，避免误判慢启动
        logLine('暂未捕获强发送信号，继续观察回复区');
      }

      // 7) 轮询直到「生成结束」信号出现（用逻辑累计延时作为时钟，兼容注入零延时单测）
      var elapsedLogicalMs = 0;
      String lastReply = '';
      var lastChangeMs = 0;
      var firstNonEmptyMs = -1;

      while (elapsedLogicalMs < timeout.inMilliseconds) {
        if (cancelled()) {
          return await finish(const WorkBuddyResult(ok: false, error: '已取消（用户主动停止）'));
        }
        snap = await _dump(maxText: 3000, maxNodes: 600);
        final nowMs = elapsedLogicalMs;

        if (isInPackage(snap)) {
          final curReply = extractReplyFromNodes(snap, cleanPrompt);
          final stopBtn = findStopGeneratingButton(snap);
          final hasActions = hasCompletionActions(snap, cleanPrompt) && stopBtn == null;

          if (curReply != lastReply) {
            lastReply = curReply;
            lastChangeMs = nowMs;
          }
          if (curReply.isNotEmpty && firstNonEmptyMs < 0) {
            firstNonEmptyMs = nowMs;
          }

          // 判定结束：
          // 1) 出现复制/分享/重新生成等完成工具条，且回复文本至少 1.2s 未再变化；或
          // 2) 没有停止生成按钮，且回复持续 3.5s 不变（且已出现超过 4.5s）
          if (curReply.isNotEmpty) {
            if (hasActions && nowMs - lastChangeMs >= 1200) {
              logLine('检测到完成操作栏（复制/重新生成），回复已稳定');
              break;
            }
            if (stopBtn == null &&
                nowMs - lastChangeMs >= 3500 &&
                firstNonEmptyMs >= 0 &&
                nowMs - firstNonEmptyMs >= 4500) {
              logLine('停止按钮消失且回复连续 3.5s 无变化，判定生成结束');
              break;
            }
          }
        }

        const stepMs = 1600;
        await _delay(const Duration(milliseconds: stepMs));
        elapsedLogicalMs += stepMs;
      }

      if (lastReply.isEmpty) {
        return await finish(WorkBuddyResult(
          ok: false,
          error: 'WorkBuddy 在 ${timeout.inSeconds} 秒内未返回可读取的回复（超时或回复结构未识别）',
        ));
      }

      // 8) 优先尝试点「复制」读取剪贴板全文（避免节点 80 字/屏幕外截断）
      final diag = <String, dynamic>{
        'finalPkg': snap.pkg,
        'screenW': snap.w,
        'screenH': snap.h,
        'dumpTruncated': snap.truncated,
        'nodeCount': snap.nodes.length,
        'anchorBottom': promptAnchorBottom(snap, cleanPrompt),
        'replyAreaBottom': replyAreaBottom(snap),
        'stopButtonLabel': findStopGeneratingButton(snap)?.primaryLabel ?? '',
        'hasCompletionActions': hasCompletionActions(snap, cleanPrompt),
        'extractedLen': lastReply.length,
        'extractedPreview':
            lastReply.length > 300 ? lastReply.substring(0, 300) : lastReply,
        'nodesSnapshot': snap.nodes
            .where((n) => n.top >= 120)
            .take(70)
            .map((n) => {
                  'cls': n.cls,
                  if (n.text.isNotEmpty)
                    'text': n.text.length > 140
                        ? '${n.text.substring(0, 140)}…(len=${n.text.length})'
                        : n.text,
                  if (n.desc.isNotEmpty)
                    'desc': n.desc.length > 140
                        ? '${n.desc.substring(0, 140)}…(len=${n.desc.length})'
                        : n.desc,
                  if (n.clickable) 'clickable': true,
                  if (n.editable) 'editable': true,
                  'bounds': n.bounds,
                })
            .toList(),
      };

      var finalReply = lastReply;
      var viaCopy = false;
      var copyBtnFound = false;
      var copiedLen = 0;
      if (preferCopyFullText && !cancelled()) {
        final copyBtn = findCopyButton(snap, cleanPrompt);
        copyBtnFound = copyBtn != null;
        if (copyBtn != null) {
          String? oldClip;
          try {
            final oldRaw = await _invoke('getClipboard');
            final oldMap = _tryDecode(oldRaw);
            if (oldMap['ok'] == true) {
              final t = (oldMap['text'] ?? '').toString();
              if (t.isNotEmpty) oldClip = t;
            }
          } catch (_) {}

          try {
            logLine('点击「复制」读取完整回复文本');
            final copyTapRaw = await _invoke('tap', {'x': copyBtn.cx, 'y': copyBtn.cy});
            diag['copyTapRaw'] = copyTapRaw;
            await _delay(const Duration(milliseconds: 800));
            var copiedText = '';
            var pasteViaInput = false;
            final clipRaw = await _invoke('getClipboard');
            final clipMap = _tryDecode(clipRaw);
            if (clipMap['ok'] == true) copiedText = (clipMap['text'] ?? '').toString().trim();

            // Android 10+ 限制后台应用读剪贴板：在 WorkBuddy 前台自己的输入框内 ACTION_PASTE，
            // 粘贴提交是异步的，必须等 800ms 后重新 dump 读取 EditText 文本，读完再清空草稿
            if (copiedText.isEmpty || copiedText.length < lastReply.length ~/ 2) {
              try {
                Future<String> pasteAndRead() async {
                  await _invoke('pasteClipboard');
                  await _delay(const Duration(milliseconds: 800));
                  final ps = await _dump(maxText: 20000, maxNodes: 800);
                  String bestTxt = '';
                  for (final n in ps.nodes) {
                    if (n.isEditTextLike && n.text.trim().isNotEmpty) {
                      if (n.text.trim().length > bestTxt.length) bestTxt = n.text.trim();
                    }
                  }
                  return bestTxt;
                }

                var pt = await pasteAndRead();
                diag['pasteAttempt1Len'] = pt.length;
                if (pt.isEmpty) {
                  // 未聚焦直接粘贴若为空：先真实点击输入框唤起焦点/InputConnection 再试一次
                  final cur = await _dump();
                  final ib = findInputBox(cur);
                  if (ib != null) {
                    await _invoke('tap', {'x': ib.cx, 'y': ib.cy});
                    await _delay(const Duration(milliseconds: 900));
                  }
                  pt = await pasteAndRead();
                  diag['pasteAttempt2Len'] = pt.length;
                }
                if (pt.isNotEmpty) {
                  copiedText = pt;
                  pasteViaInput = true;
                }
              } catch (e) {
                diag['pasteErr'] = e.toString();
              } finally {
                try {
                  await _invoke('clearInputText');
                  await _delay(const Duration(milliseconds: 250));
                  await _invoke('clearInputText');
                  await _delay(const Duration(milliseconds: 200));
                } catch (_) {}
              }
            }
            copiedLen = copiedText.length;
            if (copiedText.isNotEmpty && (lastReply.isEmpty || copiedText.length >= lastReply.length ~/ 2)) {
              finalReply = copiedText;
              viaCopy = true;
              logLine('已通过${pasteViaInput ? '输入框粘贴' : '剪贴板'}获取完整回复（${copiedText.length} 字）');
            } else {
              logLine('复制读取未获全文（长度 $copiedLen），使用节点提取文本');
            }
          } catch (_) {
            // 剪贴板失败时沿用节点提取文本
          } finally {
            if (oldClip != null) {
              try {
                await _invoke('setClipboard', {'text': oldClip});
              } catch (_) {}
            }
          }
        }
      }
      diag['copyBtnFound'] = copyBtnFound;
      diag['copiedLen'] = copiedLen;

      return await finish(WorkBuddyResult(
        ok: true,
        reply: finalReply,
        viaCopy: viaCopy,
        diagnostics: diag,
      ));
    } catch (e) {
      return await finish(WorkBuddyResult(ok: false, error: 'WorkBuddy 驱动异常：$e'));
    }
  }

  static String readEtTextOf(WbSnapshot snap) {
    final n = findInputBox(snap);
    if (n == null) return '';
    return n.text.isNotEmpty ? n.text : n.desc;
  }

  static Map<String, dynamic> _tryDecode(String raw) {
    try {
      final d = jsonDecode(raw);
      if (d is Map) return Map<String, dynamic>.from(d);
    } catch (_) {}
    return {'ok': false, 'error': raw};
  }
}
