import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'workbuddy_page.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../api.dart';
import '../assistant_turns.dart';
import '../astrobox_bridge.dart';
import '../models.dart';
import '../model_nexus.dart';
import '../phone_control.dart';
import '../p2_capabilities.dart';
import '../permission_guide.dart';
import '../permission_policy.dart';
import '../app_switch_guard.dart';
import '../ocr_receipt.dart';
import '../skydive/dsl.dart';
import '../skydive/executor.dart';
import '../skydive/safety.dart';
import '../skydive/snapshot.dart';
import '../store.dart';
import '../theme.dart';
import '../tools.dart';
import '../workbuddy_config.dart';
import '../workbuddy_ui.dart';
import '../widgets/approval_sheet.dart';
import '../widgets/ai_workspace_panel.dart';
import '../widgets/composer.dart';
import '../widgets/message_item.dart';
import 'settings_page.dart';
import 'permission_page.dart';
import 'session_drawer.dart';
import 'memory_page.dart';
import 'skills_page.dart';
import 'checkpoints_page.dart';
import 'workshop_page.dart';
import 'horizon_page.dart';
import 'comparison_page.dart';
import 'atlas_page.dart';
import 'dream_page.dart';
import 'counterfactual_page.dart';
import 'p2_capabilities_page.dart';
import '../action_history.dart';

class ChatPage extends StatefulWidget {
  final AppStore store;
  final ChatSession session;
  const ChatPage({super.key, required this.store, required this.session});

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> with WidgetsBindingObserver {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final TextEditingController _input = TextEditingController();
  final FocusNode _focus = FocusNode();
  final ScrollController _scroll = ScrollController();
  final Set<ChatMessage> _expandedHistory = {};
  final List<String> _images = <String>[];

  bool _busy = false;
  bool _optimizingPrompt = false;
  bool _voiceInputBusy = false;
  bool _cancel = false;
  bool _paused = false;
  bool _steerInterrupt = false;
  String _stopSource = '';
  String _taskToken = '';
  String _lastTaskProgress = '就绪';
  String _lastDenialReason = '';
  final Set<String> _turnAllowedKeys = <String>{};
  final Map<String, ValueNotifier<String?>> _activeApprovalSignals =
      <String, ValueNotifier<String?>>{};
  DateTime? _lastControlSyncAt;

  /// 「思考强度」选项是否展开（默认收纳成一个胶囊按钮）
  bool _thinkingOpen = false;

  /// 本次运行是否已在启动时检查过系统权限（切换会话不重复弹窗）
  static bool _startupPermissionChecked = false;

  /// 纯用户输入指令记录（绝不含 Skydive 回执，供跳转守卫判断用户到底要去哪个 App）
  final List<String> _userTaskInputs = <String>[];
  bool _taskUserHasImages = false;
  String _lastDslSnapshotPkg = '';
  String _fgLastExternalPkg = '';
  String _fgLastExternalLabel = '';
  final Set<String> _fgRecentExternalPkgs = <String>{};

  /// App 是否在前台（后台完成回复 / 需要确认时发通知用）
  bool _appInForeground = true;

  AppStore get store => widget.store;
  ChatSession get session => widget.session;

  @override
  void setState(VoidCallback fn) {
    if (!mounted) return;
    super.setState(fn);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    PhoneControl.addControlListener(_onControlEvent);
    PhoneControl.addAccessibilityListener(_onAccessibilityState);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (_startupPermissionChecked) return;
      _startupPermissionChecked = true;
      _refreshForegroundAppCache();
      // 首次启动先走「想让 Lumo 帮你做哪些事」能力引导（选能力 → 逐项开启 / 跳过），再走原有权限检查
      if (!store.onboardingDone && mounted) {
        await Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => CapabilityOnboardingPage(store: store),
        ));
        if (!mounted) return;
        store.setOnboardingDone(true);
      }
      if (store.askPermissionsOnLaunch && mounted) {
        await _checkSystemPermissions(fromLaunch: true);
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _appInForeground = true;
      // 回到 App：把还没看的通知清掉；若任务仍在后台跑，重新补发保活状态通知
      PhoneControl.cancelNotifications();
      if (_busy) _syncTaskServiceNow('当前任务继续运行中');
      _refreshForegroundAppCache();
      // 权限连续申请由 PermissionGuide 内部的挂起式 await 自动推进，这里不再重弹权限窗，避免来回切 App 时反复弹窗
    } else if (state == AppLifecycleState.paused) {
      _appInForeground = false;
    }
  }

  @override
  void dispose() {
    _cancel = true;
    _paused = false;
    for (final s in _activeApprovalSignals.values.toList()) {
      if (s.value == null) s.value = 'deny';
    }
    PhoneControl.removeControlListener(_onControlEvent);
    PhoneControl.removeAccessibilityListener(_onAccessibilityState);
    if (_taskToken.isNotEmpty) PhoneControl.stopTaskService();
    WidgetsBinding.instance.removeObserver(this);
    _input.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// 打开 App 时自动检查并连续索要全部系统权限（无障碍、悬浮窗、电池白名单、通知、相册）。
  Future<void> _checkSystemPermissions({required bool fromLaunch}) async {
    if (!mounted) return;
    await PermissionGuide.run(context, fromLaunch: fromLaunch);
  }

  Future<void> _refreshForegroundAppCache() async {
    final fg = await PhoneControl.foregroundAppInfo();
    if (fg['ok'] == true) {
      final lp = (fg['lastExternalPkg'] ?? '').toString();
      if (lp.isNotEmpty) _fgLastExternalPkg = lp;
      final ll = (fg['lastExternalLabel'] ?? '').toString();
      if (ll.isNotEmpty) _fgLastExternalLabel = ll;
      final list = fg['recentExternal'];
      if (list is List) {
        for (final e in list) {
          if (e is Map && e['package'] != null) {
            _fgRecentExternalPkgs.add(e['package'].toString());
          }
        }
      }
      if (_fgLastExternalPkg.isNotEmpty)
        _fgRecentExternalPkgs.add(_fgLastExternalPkg);
    }
  }

  String get _userInstructionText {
    if (_userTaskInputs.isNotEmpty) return _userTaskInputs.join('\n');
    final fallback = <String>[];
    for (final m in session.messages.reversed) {
      if (m.role == 'user' &&
          !m.content.startsWith('〔') &&
          m.content.trim().isNotEmpty) {
        fallback.add(m.content);
        if (fallback.length >= 4) break;
      }
    }
    return fallback.reversed.join('\n');
  }

  /// 跳转/按键守卫用的用户上下文：当前任务输入 + 本会话最近几条用户原话。
  /// 用户连续追问「作答」「继续」「为什么跳转被拦」时原话里不会再重复点名 App，
  /// 单用 [_userInstructionText] 会把前文「完成学习通的这个练习」覆盖掉，导致防乱切规则误拦。
  String get _guardContextText {
    final parts = <String>[];
    final seen = <String>{};
    for (final t in _userTaskInputs) {
      final s = t.trim();
      if (s.isNotEmpty && seen.add(s)) parts.add(s);
    }
    final recent = <String>[];
    for (final m in session.messages.reversed) {
      if (m.role != 'user' || m.content.startsWith('〔')) continue;
      final s = m.content.trim();
      if (s.isEmpty || seen.contains(s) || recent.contains(s)) continue;
      recent.add(s);
      if (recent.length >= 6) break;
    }
    parts.addAll(recent.reversed);
    return parts.join('\n');
  }

  bool _selfRequestedByUser(String userText) =>
      userText.contains('Lumo') || userText.contains('本应用');

  bool _looksLikeAnswerQuestion(String text) =>
      RegExp(r'(练习|答题|做题|答案|解答|作业|这道题|这份卷|选择题|填空题)').hasMatch(text);

  /// 核心：判断一次 open 是否允许，返回 null 放行，返回非 null 为错误 JSON 字符串
  Future<String?> _guardOpenAppErrorJson(String appQuery) async {
    final q = appQuery.trim();
    if (q.isEmpty) return null;
    await _refreshForegroundAppCache();
    final ctxText = _guardContextText;
    final userText = ctxText.toLowerCase();
    final userMentionChaoxing = userText.contains('学习通') ||
        userText.contains('超星') ||
        userText.contains('chaoxing');
    final queryIsChaoxing = q.contains('学习通') ||
        q.contains('超星') ||
        q.toLowerCase().contains('chaoxing');
    // 刚在学习通里或刚从学习通回到 Lumo（最近外部应用就是它）：允许切回继续做，不算乱跳
    final justUsedChaoxing = _fgLastExternalPkg == 'com.chaoxing.mobile' ||
        _fgRecentExternalPkgs.contains('com.chaoxing.mobile');
    if (queryIsChaoxing && !userMentionChaoxing && !justUsedChaoxing) {
      final goLast = _fgLastExternalPkg.isNotEmpty
          ? '若用户指的是「发截图给他那个 / 刚才那个 App」，请执行 open "$_fgLastExternalPkg"（${_fgLastExternalLabel.isEmpty ? _fgLastExternalPkg : _fgLastExternalLabel}）。'
          : '请先查看用户指定的应用或根据图片作答。';
      return jsonEncode({
        'ok': false,
        'code': 'E07',
        'blockedSwitch': true,
        'package': 'com.chaoxing.mobile',
        'target': '学习通',
        'error': '已拦截跳转到学习通（用户本次没有要求打开学习通，严禁把「练习/作业/答题」自动联想成学习通，也不要去应用商店下载它！）。'
            '正确做法：① 如果用户消息里附带了练习/题目截图或文字，请直接看懂图片内容作答并用 done "完整答案与解析" 汇报，不要打开任何其他 App；'
            '② 如果练习在用户的某个其他应用里，请打开用户明确指定的那个应用。$goLast',
      });
    }
    final r = await PhoneControl.resolveApp(q, allowSelf: true);
    if (r['ok'] != true) {
      if (r['ambiguous'] == true) {
        final cands = (r['candidates'] is List)
            ? (r['candidates'] as List)
                .whereType<Map>()
                .map((e) {
                  final lb = (e['label'] ?? '').toString();
                  final pk = (e['package'] ?? '').toString();
                  return lb.isEmpty ? pk : '$lb（$pk）';
                })
                .where((s) => s.isNotEmpty)
                .take(6)
                .toList()
            : const <String>[];
        final candHint = cands.isEmpty ? '' : '候选：${cands.join('、')}。';
        return jsonEncode({
          'ok': false,
          'code': 'E07',
          'blockedSwitch': true,
          'ambiguous': true,
          'error': '「$q」匹配到多个应用。$candHint'
              '不要反问用户：请从候选中挑最贴近用户说法的那个，直接 open "候选的应用名或包名" 继续；'
              '只有候选都和用户说的对不上时才 done 让用户确认。',
        });
      }
      return null; // 未找到应用交给原生 openApp 返回标准错误
    }
    final pkg = (r['package'] ?? '').toString();
    final label = (r['label'] ?? '').toString();
    final reason = evaluateAppJump(
      targetPkg: pkg,
      targetLabel: label,
      userText: ctxText,
      recentExternalPkgs: _fgRecentExternalPkgs,
      lastExternalPkg: _fgLastExternalPkg,
      lastExternalLabel: _fgLastExternalLabel,
      selfRequestedByUser: _selfRequestedByUser(ctxText),
    );
    if (reason == null) return null;
    return jsonEncode({
      'ok': false,
      'code': 'E07',
      'blockedSwitch': true,
      'target': label,
      'package': pkg,
      'error': reason,
    });
  }

  /// 普通工具 / DSL call 工具切换守卫
  Future<String?> _guardToolSwitch(
      String name, Map<String, dynamic> args) async {
    if (name == 'phone_open_app') {
      return _guardOpenAppErrorJson((args['app'] ?? '').toString());
    }
    if (name == 'phone_global') {
      final action = (args['action'] ?? '').toString();
      final reason =
          evaluateGlobalKey(keyName: action, userText: _guardContextText);
      if (reason != null) {
        return jsonEncode({
          'ok': false,
          'code': 'E07',
          'blockedSwitch': true,
          'error': reason
        });
      }
    }
    return null;
  }

  /// Skydive DSL 动作级守卫：拦截擅自 open 无关 App（尤其学习通）、全局 HOME/最近任务、自身聊天页盲触
  Future<Map<String, dynamic>?> _guardDslAction(DslAction a) async {
    final userText = _guardContextText;
    if (a.verb == 'open') {
      final err = await _guardOpenAppErrorJson((a.text ?? '').toString());
      if (err == null) return null;
      final m = jsonDecode(err);
      return m is Map ? Map<String, dynamic>.from(m) : {'error': err};
    }
    if (a.verb == 'key') {
      final reason =
          evaluateGlobalKey(keyName: a.keyName ?? '', userText: userText);
      if (reason != null) {
        return {'code': 'E07', 'blockedSwitch': true, 'error': reason};
      }
      return null;
    }
    if (const {'tap', 'press', 'swipe', 'type'}.contains(a.verb) &&
        _lastDslSnapshotPkg == 'com.pocketagent.pocket_agent' &&
        !_selfRequestedByUser(userText)) {
      final namedApp = detectExplicitAppMention(userText);
      final imgHint = namedApp != null
          ? '用户已点名应用「$namedApp」：要操作它请用 open "$namedApp" 打开后再操作，不要点 Lumo 本机界面。'
          : _taskUserHasImages
              ? '用户本条任务附带了截图/图片，请直接看图（纯文本模型看回执里的 OCR 文字）理解题目并用 done 给出答案，不要去打开学习通或其他 App！'
              : '';
      return {
        'code': 'E07',
        'blockedSelfUi': true,
        'error': '当前前台是Lumo自身页面（用户正在这里查看或发截图），已保护性拦截本机屏幕点击/输入，不会强行切走你的屏幕。'
            '$imgHint若用户明确要求操作某个外部应用，请用 open 打开用户指定的那个应用；若已完成请用 done 汇报。',
      };
    }
    return null;
  }

  // ---------- 交互 ----------

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _pickImages() async {
    try {
      final files = await ImagePicker().pickMultiImage(imageQuality: 85);
      if (files.isEmpty) return;
      setState(() {
        _images.addAll(files.take(4).map((f) => f.path));
      });
    } catch (e) {
      _snack('选择图片失败：${describeError(e)}');
    }
  }

  Future<void> _optimizePrompt() async {
    final original = _input.text.trim();
    if (original.isEmpty) {
      _snack('先输入需要优化的提示词');
      return;
    }
    if (_busy || _optimizingPrompt) {
      _snack('请等当前请求结束后再优化提示词');
      return;
    }
    final channel = store.currentChannel;
    if (channel == null || channel.apiKey.trim().isEmpty) {
      _snack('请先配置模型渠道和 API Key');
      return;
    }

    setState(() => _optimizingPrompt = true);
    final optimized = StringBuffer();
    try {
      await for (final delta in ApiClient.chatStream(
        channel: channel,
        model: channel.model,
        messages: [
          {
            'role': 'system',
            'content':
                '你是提示词编辑助手。把用户草稿改写成清晰、具体、可执行的提示词。保留原目标、事实和限制，不回答原任务，不擅自增加背景。保留原语言；只输出改写后的提示词，不要标题、引号或解释。',
          },
          {'role': 'user', 'content': original},
        ],
      )) {
        optimized.write(delta.text);
      }

      final result = optimized.toString().trim();
      if (result.isEmpty) throw ApiException('模型没有返回优化结果');
      if (!mounted) return;
      if (_input.text.trim() != original) {
        _snack('输入内容已变化，未覆盖你的新内容');
        return;
      }
      _input.value = TextEditingValue(
        text: result,
        selection: TextSelection.collapsed(offset: result.length),
      );
      _focus.requestFocus();
      _snack('提示词已优化，请检查后发送');
    } catch (error) {
      _snack('提示词优化失败：${describeError(error)}');
    } finally {
      if (mounted) setState(() => _optimizingPrompt = false);
    }
  }

  void _send() {
    final text = _input.text.trim();
    if (text.isEmpty && _images.isEmpty) return;
    final images = List<String>.from(_images);
    _input.clear();
    setState(() => _images.clear());
    _sendText(text, images);
  }

  Future<void> _voiceInput() async {
    if (_voiceInputBusy) return;
    final available = await PhoneControl.hasSpeechActivity();
    if (!mounted || _voiceInputBusy) return;
    if (!available) {
      _focus.requestFocus();
      _snack('无法打开系统语音识别界面。可使用输入法的语音功能或直接打字。');
      return;
    }
    final consent = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('语音输入说明'),
        content: const Text(
          '点继续后将使用系统语音识别，可能直接开始收音。系统识别服务可能在线处理音频。识别结果只填入输入框，不会自动发送给 Lumo。',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(c).pop(false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.of(c).pop(true),
              child: const Text('继续')),
        ],
      ),
    );
    if (consent != true || !mounted) return;
    setState(() => _voiceInputBusy = true);
    try {
      final permission = await PhoneControl.requestMicPermission();
      if (!mounted) return;
      if (!permission.microphone) {
        _snack('麦克风权限未授予，语音输入没有启动');
        return;
      }
      final result = await PhoneControl.recognizeSpeech();
      if (!mounted) return;
      final status = (result['status'] ?? '').toString();
      if (status == 'ok') {
        final recognized = (result['text'] ?? '').toString().trim();
        if (recognized.isEmpty) return;
        final existing = _input.text.trimRight();
        final combined =
            existing.isEmpty ? recognized : '$existing\n$recognized';
        _input.value = TextEditingValue(
          text: combined,
          selection: TextSelection.collapsed(offset: combined.length),
        );
        _focus.requestFocus();
        _snack(_busy ? '语音已转成插话草稿；检查后点发送' : '语音已转成草稿；检查后点发送');
      } else if (status != 'cancelled') {
        final detail = (result['error'] ?? '').toString().trim();
        if (status == 'unavailable') _focus.requestFocus();
        _snack(status == 'empty'
            ? '没有识别到语音'
            : '系统语音识别不可用${detail.isEmpty ? '' : '：$detail'}。可用输入法语音或继续打字。');
      }
    } finally {
      if (mounted) setState(() => _voiceInputBusy = false);
    }
  }

  void _sendText(String text, List<String> images) {
    if (text.isEmpty && images.isEmpty) return;
    final clean = text.trim();
    if (!_busy) {
      _userTaskInputs.clear();
      _taskUserHasImages = images.isNotEmpty;
    } else if (images.isNotEmpty) {
      _taskUserHasImages = true;
    }
    if (clean.isNotEmpty && !clean.startsWith('〔')) {
      _userTaskInputs.add(clean);
      if (_userTaskInputs.length > 8) _userTaskInputs.removeAt(0);
    }
    _refreshForegroundAppCache();
    if (_busy) {
      // 运行中插话（Steer）：把新指令加入对话上下文，并打断当前模型流/当前批次，
      // 下一轮立即带着用户的新指令重新决策，而不是把消息吞掉只能干等。
      final content = text.isEmpty ? '〔用户中途插话·图片〕' : '〔用户插话〕$text';
      session.messages.add(ChatMessage(
        id: newId(),
        role: 'user',
        userAuthored: true,
        content: content,
        images: images,
      ));
      _steerInterrupt = true;
      _paused = false;
      store.touch(session);
      setState(() {});
      _scrollToEnd();
      _snack('已插入纠偏指令，正在打断当前步骤并让模型按新指令继续');
      return;
    }
    final msg = ChatMessage(
      id: newId(),
      role: 'user',
      userAuthored: true,
      content: text,
      images: images,
    );
    session.messages.add(msg);
    store.touch(session);
    setState(() {});
    _scrollToEnd();
    _runAgent();
  }

  String _latestUserPrompt() {
    for (final m in session.messages.reversed) {
      if (m.role == 'user' && m.content.trim().isNotEmpty) {
        final hasImg = m.images.isNotEmpty;
        return hasImg
            ? '${m.content.trim()}\n（注：用户消息还附带了图片，当前 WorkBuddy 文字输入通道未附带图片，请基于文字回答）'
            : m.content.trim();
      }
    }
    return '请根据当前对话上下文回答。';
  }

  Future<void> _runAgent() async {
    if (_busy) return;
    final selectedChannel = store.currentChannel;
    if (selectedChannel == null) {
      session.messages.add(ChatMessage(
        id: newId(),
        role: 'assistant',
        content: '还没有配置模型渠道。点右上角或菜单里的「设置」，填入 Base URL、API Key 和模型名就能开始对话。',
      ));
      store.touch(session);
      setState(() {});
      return;
    }
    var channel = selectedChannel;
    if (!channel.isWorkBuddyUi && channel.apiKey.isEmpty) {
      session.messages.add(ChatMessage(
        id: newId(),
        role: 'assistant',
        content: '当前渠道「${channel.name}」还没有填 API Key，请到设置里补上。',
      ));
      store.touch(session);
      setState(() {});
      return;
    }

    // Skydive DSL v2 模式：模型只输出 DSL 动作，本机 DSL 执行器负责校验与执行
    // （预设为 chat / 伙伴 这类「不调用工具」的纯聊天模式时不走 DSL）
    if (store.skydiveDslMode &&
        !channel.isWorkBuddyUi &&
        presetUsesTools(session.preset)) {
      return _runDslAgent(channel);
    }

    setState(() {
      _busy = true;
      _cancel = false;
      _paused = false;
      _steerInterrupt = false;
      _stopSource = '';
      _turnAllowedKeys.clear();
    });
    await _startTaskControls('任务已启动，正在连接模型…');

    try {
      // WorkBuddy UI 模型渠道：直接驱动 WorkBuddy App 界面完成一次性问答（非 API，不走工具循环）
      if (channel.isWorkBuddyUi) {
        final prompt = _latestUserPrompt();
        final wbMsg = ChatMessage(
          id: newId(),
          role: 'assistant',
          streaming: true,
          content: '正在通过 WorkBuddy App 思考（界面驱动，非 API）…',
        );
        session.messages.add(wbMsg);
        store.touch(session);
        setState(() {});
        _scrollToEnd();

        final timeoutSec = await WbConfig.timeoutSec();
        final preferCopy = await WbConfig.preferCopy();
        final client = WorkBuddyUiClient(onLog: (line) {
          if (!mounted || _cancel) return;
          wbMsg.reasoning = '${wbMsg.reasoning}$line\n';
          _syncTaskProgress('WorkBuddy：$line');
        });
        WorkBuddyResult wbRes;
        try {
          wbRes = await client.ask(
            prompt,
            timeout: Duration(seconds: timeoutSec),
            preferCopyFullText: preferCopy,
            returnToCaller: true,
            isCancelled: () => _cancel || _steerInterrupt,
          );
        } catch (e) {
          wbRes = WorkBuddyResult(ok: false, error: describeError(e));
        }

        if (wbRes.ok && !_cancel && wbRes.reply.trim().isNotEmpty) {
          wbMsg.content = wbRes.reply.trim();
          final r = wbMsg.reasoning;
          wbMsg.reasoning =
              '$r（用时 ${(wbRes.elapsedMs / 1000).toStringAsFixed(1)}s · 全文方式：${wbRes.viaCopy ? "剪贴板复制" : "节点读取"}）';
          wbMsg.streaming = false;
          store.touch(session);
          setState(() {});
          _scrollToEnd();
          return;
        }
        session.messages.remove(wbMsg);
        if (_cancel) {
          if (_stopSource.isEmpty) _stopSource = '手动停止';
          return;
        }
        final canFallback = await WbConfig.fallbackDeepSeek();
        ModelChannel? fb;
        for (final c in store.channels) {
          if (!c.isWorkBuddyUi && c.apiKey.trim().isNotEmpty) {
            fb = c;
            break;
          }
        }
        if (!canFallback || fb == null) {
          session.messages.add(ChatMessage(
            id: newId(),
            role: 'assistant',
            content: !canFallback
                ? '⚠️ WorkBuddy 本次未能返回有效回复：${wbRes.error}\n\n（已在 WorkBuddy 外脑设置中关闭「失败后自动回退」，可开启回退或到 WorkBuddy 外脑页运行测试排查）'
                : '⚠️ WorkBuddy 本次未能返回有效回复：${wbRes.error}\n\n（没有找到可回退的 API 模型渠道，请先在设置中添加 DeepSeek 等 API 渠道）',
          ));
          store.touch(session);
          setState(() {});
          _scrollToEnd();
          return;
        }
        channel = fb;
        _snack('WorkBuddy 未成功，已自动回退「${fb.name}」继续回答');
        _syncTaskProgress('回退 API 渠道继续回答…', force: true);
      }

      // 单次任务最多允许的工具调用轮数：普通问答几轮就够，
      // 手机屏幕操作（看屏→点击→再看屏…）每一步占一轮，一步都不能省。
      // v1.1.10 起默认不限制轮数（设置 → 工具权限 →「不限制工具调用轮数」）。
      // 只有用户手动关掉那个开关时才启用下面的 maxRounds 上限。
      const maxRounds = 200;
      var autoContinueStreak = 0;
      for (var round = 0;; round++) {
        if (_cancel) break;
        _steerInterrupt = false;
        _syncTaskProgress('第 ${round + 1} 轮：模型思考/输出中…');
        if (!store.unlimitedToolRounds && round >= maxRounds) {
          // 达到上限时给出明确收尾，不再悄无声息地停住
          session.messages.add(ChatMessage(
            id: newId(),
            role: 'assistant',
            content:
                '已达到单次任务 $maxRounds 轮工具调用上限，先停在这里。回复「继续」我会接着做；也可以在 设置 → 工具权限 里打开「不限制工具调用轮数」取消上限。',
          ));
          store.touch(session);
          setState(() {});
          _scrollToEnd();
          break;
        }
        final assistant =
            ChatMessage(id: newId(), role: 'assistant', streaming: true);
        session.messages.add(assistant);
        store.touch(session);
        setState(() {});
        _scrollToEnd();

        final apiMessages = await _buildApiMessages(
          includeImages: store.modelSeesImages(channel.model),
        );
        final roundTools = presetUsesTools(session.preset)
            ? builtinTools
            : const <Map<String, dynamic>>[];
        final hasImages =
            session.messages.any((message) => message.images.isNotEmpty);
        final routeCandidates = store.modelRouteCandidates(
          channel,
          allowAlternates: roundTools.isEmpty && !hasImages,
        );
        var acc = '';
        var accReason = '';
        List<ToolCallInfo>? calls;

        var fatalApiError = false;
        var requestSucceeded = false;
        var routeIndex = 0;
        var cacheHitShown = false;
        while (routeIndex < routeCandidates.length &&
            !requestSucceeded &&
            !fatalApiError) {
          final requestChannel = routeCandidates[routeIndex];
          channel = requestChannel;
          final routeWatch = Stopwatch()..start();
          var apiTry = 0;
          var switchToNextRoute = false;
          while (!requestSucceeded && !fatalApiError) {
            try {
              await for (final d in ApiClient.chatStream(
                channel: requestChannel,
                model: requestChannel.model,
                messages: apiMessages,
                tools: roundTools,
                reasoningEffort: store.thinkingEffort,
                useResponseCache:
                    store.neuralCacheEnabled && roundTools.isEmpty,
              )) {
                if (_cancel || _steerInterrupt) break;
                if (d.fromCache && !cacheHitShown) {
                  cacheHitShown = true;
                  _snack('已使用本机精确缓存（本次未联网）');
                  _syncTaskProgress('本机精确缓存命中', force: true);
                }
                if (d.reasoning.isNotEmpty) {
                  accReason += d.reasoning;
                  assistant.reasoning = accReason;
                  setState(() {});
                  _scrollToEnd();
                }
                if (d.text.isNotEmpty) {
                  acc += d.text;
                  assistant.content = acc;
                  setState(() {});
                  _scrollToEnd();
                }
                if (d.toolCalls != null) calls = d.toolCalls;
                if ((d.text.isNotEmpty || d.reasoning.isNotEmpty) &&
                    store.floatingOverlayEnabled) {
                  final src = acc.isNotEmpty ? acc : accReason;
                  final tail =
                      src.length > 260 ? src.substring(src.length - 260) : src;
                  _syncTaskProgress(
                    acc.isNotEmpty ? '正在生成回复…' : '正在思考推理…',
                    detail: tail,
                  );
                }
              }
              requestSucceeded = true;
              if (!_cancel && !_steerInterrupt && !cacheHitShown) {
                store.recordModelSuccess(
                    requestChannel.id, routeWatch.elapsedMilliseconds);
              }
              break;
            } catch (e) {
              // 网络抖动 / 超时 / 限流 429 / 服务端 5xx 自动退避重试。
              if (!_cancel &&
                  !_steerInterrupt &&
                  isRetryableApiError(e) &&
                  apiTry < 3) {
                final delay = apiRetryDelay(apiTry + 1);
                assistant.streaming = false;
                assistant.content =
                    '🔄 网络波动，正在自动重试（第 ${apiTry + 1}/3 次，等待 ${delay.inSeconds} 秒）：${describeError(e)}';
                store.touch(session);
                setState(() {});
                _syncTaskProgress('网络波动，自动重试中（${apiTry + 1}/3）…', force: true);
                _scrollToEnd();
                final endAt = DateTime.now().add(delay);
                while (DateTime.now().isBefore(endAt) &&
                    !_cancel &&
                    !_steerInterrupt) {
                  await Future<void>.delayed(const Duration(milliseconds: 200));
                }
                if (_cancel || _steerInterrupt) {
                  assistant.streaming = false;
                  assistant.content = '（已停止生成）';
                  store.touch(session);
                  setState(() {});
                  requestSucceeded = true;
                  break;
                }
                acc = '';
                accReason = '';
                calls = null;
                assistant.reasoning = '';
                assistant.content = '';
                assistant.streaming = true;
                store.touch(session);
                setState(() {});
                apiTry++;
                continue;
              }

              if (isRetryableApiError(e)) {
                store.recordModelFailure(requestChannel.id);
              }
              final canSwitchChannel = !_cancel &&
                  !_steerInterrupt &&
                  isRetryableApiError(e) &&
                  roundTools.isEmpty &&
                  !hasImages &&
                  acc.isEmpty &&
                  accReason.isEmpty &&
                  calls == null &&
                  routeIndex + 1 < routeCandidates.length;
              if (canSwitchChannel) {
                routeIndex++;
                channel = routeCandidates[routeIndex];
                acc = '';
                accReason = '';
                calls = null;
                assistant.reasoning = '';
                assistant.content = '';
                assistant.streaming = true;
                store.touch(session);
                setState(() {});
                final policy = modelRoutePolicyFrom(store.modelRoutePolicy);
                _snack('当前渠道暂不可用，按${policy.label}切换到「${channel.name}」');
                _syncTaskProgress('切换备用模型渠道：${channel.name}', force: true);
                switchToNextRoute = true;
                break;
              }

              assistant.streaming = false;
              final offlineHint =
                  store.neuralCacheEnabled && isNetworkUnavailableError(e)
                      ? '\n\n本机离线备用未命中：没有与当前完整上下文匹配的精确缓存。'
                      : '';
              assistant.content = acc.isEmpty
                  ? '⚠️ 请求失败：${describeError(e)}$offlineHint'
                  : '$acc\n\n⚠️ 请求中断：${describeError(e)}';
              store.touch(session);
              setState(() {});
              fatalApiError = true;
              break;
            }
          }
          if (switchToNextRoute) continue;
        }
        if (fatalApiError) break;

        assistant.streaming = false;
        if (acc.isNotEmpty) {
          assistant.content = acc;
        } else if (_cancel) {
          assistant.content = '（已停止生成）';
        } else if (calls != null && calls.isNotEmpty) {
          // 这一轮只发起了工具调用，没有正文：不显示占位文案，只显示工具卡片
          assistant.content = '';
        } else {
          assistant.content = '（本轮没有返回内容）';
        }
        store.touch(session);
        setState(() {});

        if (_cancel) break;
        if (_steerInterrupt) {
          // 流式输出中收到了插话：丢弃未执行的工具调用，立即进入下一轮让模型读插话消息
          _steerInterrupt = false;
          calls = null;
          if (acc.trim().isEmpty) {
            session.messages.remove(assistant);
          } else {
            assistant.content = acc;
          }
          store.touch(session);
          setState(() {});
          continue;
        }

        if (calls != null && calls.isNotEmpty) {
          autoContinueStreak = 0;
          final toolList = List<ToolCallInfo>.from(calls);
          for (var ci = 0; ci < toolList.length; ci++) {
            if (_cancel) {
              // 用户中途停止时，补齐当前 assistant toolCall 的配对 tool 消息，防止下次请求报 400
              final cur = toolList[ci];
              session.messages.add(ChatMessage(
                id: newId(),
                role: 'tool',
                content: '（已取消：任务被停止，未执行该工具）',
                toolCallId: cur.id,
              ));
              for (var rest = ci + 1; rest < toolList.length; rest++) {
                final rc = toolList[rest];
                session.messages.add(ChatMessage(
                  id: newId(),
                  role: 'assistant',
                  content: '',
                  toolCall: rc,
                  toolStatus: 'denied',
                ));
                session.messages.add(ChatMessage(
                  id: newId(),
                  role: 'tool',
                  content: '（已取消：任务被停止，未执行该工具）',
                  toolCallId: rc.id,
                ));
              }
              break;
            }

            await _waitIfPaused();
            if (_cancel) {
              session.messages.add(ChatMessage(
                id: newId(),
                role: 'tool',
                content: '（已取消：任务被停止，未执行该工具）',
                toolCallId: toolList[ci].id,
              ));
              break;
            }

            final call = toolList[ci];
            ChatMessage holder;
            if (ci == 0) {
              holder = assistant;
              holder.toolCall = call;
              holder.toolStatus = 'pending';
              store.touch(session);
              setState(() {});
            } else {
              holder = ChatMessage(
                id: newId(),
                role: 'assistant',
                content: '',
                toolCall: call,
                toolStatus: 'pending',
              );
              session.messages.add(holder);
              store.touch(session);
              setState(() {});
              _scrollToEnd();
            }

            final beforeApproval = store.policyFor(session);
            final trace = actionHistory.nextBatch();
            final elapsed = Stopwatch()..start();
            String decision;
            try {
              decision = await _askApproval(call);
            } catch (e) {
              _lastDenialReason = '审批流程异常：$e';
              decision = 'deny';
            }
            if (decision != 'deny' && !_cancel && !isReadOnlyTool(call.name)) {
              holder.toolStatus = 'executing';
              try {
                await store.save(requireWrite: true);
              } catch (_) {
                _lastDenialReason = '无法保存执行状态，已停止本次操作';
                decision = 'deny';
              }
              if (!mounted) return;
              if (store.sessionById(session.id) != session) {
                _cancel = true;
              }
            }
            if (decision != 'deny') await _waitIfPaused();
            final currentPolicy = store.policyFor(session);
            if (!isReadOnlyTool(call.name) &&
                (currentPolicy.isReadOnly ||
                    currentPolicy.mode != beforeApproval.mode ||
                    currentPolicy.phoneConfirm !=
                        beforeApproval.phoneConfirm)) {
              _lastDenialReason = '审批期间权限已变更，请重新发起操作';
              decision = 'deny';
            }
            if (_cancel) decision = 'deny';
            actionHistory.add(ActionRecord(
                trace,
                1,
                elapsed.elapsedMilliseconds,
                'tool',
                decision == 'deny' ? (_cancel ? 'E11' : 'E12') : 'authorized'));
            if (decision == 'deny' && _cancel) {
              holder.toolStatus = 'denied';
              session.messages.add(ChatMessage(
                id: newId(),
                role: 'tool',
                content: '（已取消：任务被停止，未执行该工具）',
                toolCallId: call.id,
              ));
              store.touch(session);
              setState(() {});
              break;
            }
            if (decision == 'deny') {
              holder.toolStatus = 'denied';
              session.messages.add(ChatMessage(
                id: newId(),
                role: 'tool',
                content:
                    '未执行 ${call.name}：${_lastDenialReason.isEmpty ? "用户拒绝" : _lastDenialReason}。请不要原样重试该操作，可向用户说明原因或换安全方式。',
                toolCallId: call.id,
              ));
              store.touch(session);
              setState(() {});
              _scrollToEnd();
              // 拒绝单次工具不杀死整个任务，把结果交回模型让它调整策略
              continue;
            }
            if (decision == 'always') store.allowToolAlways(call.name);
            holder.toolStatus = 'allowed';
            setState(() {});

            _syncTaskProgress('执行工具：${call.name}', force: true);
            String result;
            try {
              result = await runTool(
                call.name,
                call.arguments,
                store: store,
                skillRunner: _runNamedSkill,
                switchGuard: _guardToolSwitch,
              );
            } catch (e) {
              // 单工具异常兜底：捕获后作为工具结果喂回模型继续决策，绝不直接终止整个任务
              result = '工具执行异常（本机已捕获，任务未终止，请换方式或重新读取屏幕后继续）：$e';
            }
            holder.toolResult = result;
            session.messages.add(ChatMessage(
              id: newId(),
              role: 'tool',
              content: result,
              toolCallId: call.id,
            ));
            store.touch(session);
            setState(() {});
            _scrollToEnd();
            if (_cancel) break;
          }
          if (_cancel) break;
          continue;
        }
        // 模型把工具调用以野生 DSML 文本形式吐出（未进 tool_calls 字段）时，转成 DSL 执行并喂回结果继续跑
        if (!_cancel && acc.contains('DSML') && acc.contains('invoke')) {
          final dslScript = _tryConvertDsml(acc);
          if (dslScript != null) {
            // 把原始尖括号标签清洗为干净 DSL：界面不再满屏 <｜｜calls>，后续上下文也不会诱导模型模仿标签
            assistant.content = dslScript;
            autoContinueStreak = 0;
            try {
              final dslBatch = DslParser.parse(dslScript);
              final dExec = _buildDslExecutor(progressPrefix: '[标签指令] ');
              final dRes = await dExec.submit(dslBatch,
                  id: 'dsml_${DateTime.now().millisecondsSinceEpoch}');
              session.messages.add(ChatMessage(
                id: newId(),
                role: 'user',
                content:
                    '〔本机已代执行你输出的标签指令〕执行回执：${dRes.receipt}。请继续完成任务；后续请调用标准 phone_* 工具或纯文本动作，不要输出尖括号标签。',
              ));
              store.touch(session);
              setState(() {});
              _scrollToEnd();
              if (_cancel) break;
              continue;
            } catch (e) {
              session.messages.add(ChatMessage(
                id: newId(),
                role: 'user',
                content:
                    '〔回执〕标签指令执行异常（$e），请改用正规 JSON 工具调用 phone_* / doudizhu_hint 继续，不要输出尖括号标签。',
              ));
              store.touch(session);
              setState(() {});
              _scrollToEnd();
              if (_cancel) break;
              continue;
            }
          }
        }
        if (_cancel) break;
        // 模型只说了「我先打开…/接下来我将…」却没调工具，或返回空内容：
        // 不直接把任务当完成收尾，自动提醒它继续调用工具（最多连续 2 次防死循环）。
        if (acc.trim().isEmpty || looksLikeUnfinishedPlan(acc)) {
          if (autoContinueStreak < 2) {
            autoContinueStreak++;
            if (acc.trim().isEmpty) {
              session.messages.remove(assistant);
            }
            session.messages.add(ChatMessage(
              id: newId(),
              role: 'user',
              content:
                  '〔本机提示〕你刚才没有调用任何工具就停住了。若任务尚未完成，请立即调用工具执行下一步；若确实已全部完成，请直接给出最终结果。',
            ));
            store.touch(session);
            setState(() {});
            _syncTaskProgress('模型未调用工具，自动提醒继续执行（$autoContinueStreak/2）…',
                force: true);
            continue;
          }
          if (acc.trim().isEmpty) {
            assistant.content = '（模型连续未返回有效内容，已自动重试恢复。可回复「继续」接着执行）';
            store.touch(session);
            setState(() {});
          }
        }
        break;
      }
    } finally {
      await _finishTaskRun();
      _notifyRunFinished();
    }
  }

  void _togglePauseLocal() {
    if (!_busy) return;
    setState(() => _paused = !_paused);
    _syncTaskProgress(_paused ? '已暂停（点继续恢复）' : '已继续运行', force: true);
    PhoneControl.updateTaskService(_paused ? '已暂停（点「继续」恢复）' : '已继续运行',
        paused: _paused, overlay: store.floatingOverlayEnabled);
    // 原生侧 TaskRuntime.isPaused 同步翻转由 Dart 触发后通知原生对齐（见下方原生接口）
    PhoneControl.setPausedNative(_paused);
  }

  void _openSkillsPage() {
    FocusScope.of(context).unfocus();
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => SkillsPage(store: store),
    ));
  }

  /// 最近一条助手回复的摘要（通知正文用）
  String? _lastReplyPreview() {
    for (final m in session.messages.reversed) {
      if (m.role == 'assistant' && m.content.trim().isNotEmpty) {
        final t = m.content.trim().replaceAll(RegExp(r'\s+'), ' ');
        return t.length > 80 ? '${t.substring(0, 80)}…' : t;
      }
    }
    return null;
  }

  /// App 在后台时助手跑完一轮：发通知提醒，点通知回到 App 看结果
  void _notifyRunFinished() {
    if (_appInForeground || _cancel || !store.notifyOnEvents) return;
    final preview = _lastReplyPreview();
    if (preview == null || preview.isEmpty) return;
    final failed = preview.startsWith('⚠️');
    PhoneControl.notify(
      failed ? '助手回复失败' : '助手已完成回复',
      preview,
      id: 1001,
    );
  }

  Future<String> _askApproval(ToolCallInfo call) async {
    _lastDenialReason = '';
    final policy = store.policyFor(session);
    // 「仅可查看」档：只放行纯本地只读工具，任何会改手机/外部状态的动作直接拒绝
    if (policy.isReadOnly) {
      if (isReadOnlyTool(call.name)) return 'allow';
      _lastDenialReason =
          '当前对话权限为「仅可查看」，不允许执行 ${call.name}（可在对话首页「这次对话的权限」里调整）';
      _snack('当前对话为「仅可查看」：已拒绝 ${call.name}');
      return 'deny';
    }
    // 本地非操作类工具直接放行（技能工具内部步骤另有 DslExecutor 安全闸）
    if (call.name == 'memory_save' ||
        call.name == 'memory_forget' ||
        call.name == 'doudizhu_hint' ||
        call.name == 'skill_save' ||
        call.name == 'skill_list' ||
        call.name == 'skill_run') {
      return 'allow';
    }

    if (store.normalToolSafetyEnabled) {
      Map<String, dynamic> args = const {};
      try {
        final d = jsonDecode(call.arguments);
        if (d is Map) args = Map<String, dynamic>.from(d);
      } catch (_) {}
      var pkg = '';
      var targetText = '';
      var isPasswordTarget = false;
      // 坐标点击：现场探测目标坐标处的节点文字与包名，让点「支付/充值」按钮也能触发 L3 确认
      if (call.name == 'phone_tap' ||
          call.name == 'phone_input' ||
          call.name == 'phone_tap_text' ||
          call.name == 'phone_swipe') {
        double? x, y;
        if (call.name == 'phone_tap') {
          x = (args['x'] as num?)?.toDouble();
          y = (args['y'] as num?)?.toDouble();
        }
        final ti = await PhoneControl.targetInfo(x: x, y: y);
        if (ti != null) {
          pkg = (ti['pkg'] ?? '').toString();
          if (call.name == 'phone_tap') {
            targetText = '${ti['text'] ?? ''} ${ti['desc'] ?? ''}'.trim();
          }
          isPasswordTarget = ti['password'] == true;
        }
      }
      final dec = SafetyEngine.evaluateToolCall(
        call.name,
        args,
        pkg: pkg,
        targetText: targetText,
        isPasswordTarget: isPasswordTarget,
        autoApproveAll: store.autoApproveAllTools ||
            store.autoAllowedTools.contains(call.name),
      );
      if (dec.isBlock) {
        _lastDenialReason = dec.reason;
        _snack('安全拦截：${dec.reason}');
        return 'deny';
      }
      // 新权限策略：按本次对话的权限档 + 手机操控确认策略合成最终动作
      final isPhoneTool = isPhoneControlTool(call.name);
      final pdec = policy.decide(
        level: dec.level,
        safetyAllowed: dec.isAllow,
        isPhone: isPhoneTool,
        readOnlyAction: isReadOnlyTool(call.name),
      );
      if (pdec == decisionDeny) {
        _lastDenialReason =
            '当前对话权限为「仅可查看」，不允许执行 ${call.name}（可在对话首页「这次对话的权限」里调整）';
        _snack('当前对话为「仅可查看」：已拒绝 ${call.name}');
        return 'deny';
      }
      if (pdec == decisionAllow) return 'allow';
      if (dec.level != 'L3' && _turnAllowedKeys.contains(call.name)) {
        return 'allow';
      }
      final allowTurnOrAlways =
          policy.canAllowForTurn(level: dec.level, isPhone: isPhoneTool);
      final compactArgs = call.arguments.length > 180
          ? '${call.arguments.substring(0, 180)}…'
          : call.arguments;
      final what = call.name == 'phone_tap'
          ? '点击屏幕 (${args['x']}, ${args['y']})${targetText.isNotEmpty ? " · 目标「$targetText」" : ""}'
          : '${call.name} $compactArgs';
      _syncTaskProgress('等待确认：${call.name}', force: true);
      final choice = await _confirmUnified(
        title: '需要你的确认（${dec.level}）',
        lines: [
          '工具：$what',
          '风险：${dec.reason}',
          '本次对话权限：${permTitle(store.effectivePermissionMode(session))}',
          if (pkg.isNotEmpty) '所在应用：$pkg',
        ],
        notifyBody: '$what · ${dec.reason}',
        safetyLevel: dec.level,
        allowTurn: allowTurnOrAlways,
        allowAlways: allowTurnOrAlways,
      );
      if (choice == 'turn') {
        _turnAllowedKeys.add(call.name);
        return 'allow';
      }
      if (choice == 'deny') {
        _lastDenialReason = '用户拒绝或确认超时（30秒未确认自动拒绝）';
      }
      return choice;
    }

    // 用户手动关闭普通模式安全闸时：沿用旧版审批逻辑
    if (store.autoApproveAllTools) return 'allow';
    if (store.autoAllowedTools.contains(call.name)) return 'allow';
    HapticFeedback.mediumImpact();
    final result = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => ApprovalSheet(call: call),
    );
    return result ?? 'deny';
  }

  // ---------- P0：统一停止 / 暂停 / 保活 / 悬浮胶囊 / 通知栏审批 / 插话 / 技能回放 ----------

  void _onAccessibilityState(PhoneControlStatus status) {
    if (!mounted ||
        !shouldStopForAccessibilityLoss(status: status, taskActive: _busy)) {
      return;
    }
    // 权限撤销/服务解绑是内部强制停止来源，不经过 UI 误触保护窗口。
    _requestStop('系统无障碍授权已撤销');
  }

  void _onControlEvent(Map<String, dynamic> ev) {
    if (!mounted) return;
    final type = (ev['type'] ?? '').toString();
    switch (type) {
      case 'approvalChoice':
        final id = (ev['approvalId'] ?? '').toString();
        final choice = (ev['choice'] ?? 'deny').toString();
        final s = _activeApprovalSignals[id];
        if (s != null && s.value == null) {
          s.value = choice == 'allow' ? 'allow' : 'deny';
        }
        break;
      case 'stopTask':
        final tk = (ev['token'] ?? '').toString();
        if (tk.isNotEmpty && _taskToken.isNotEmpty && tk != _taskToken) return;
        _requestStop(
          (ev['source'] ?? '外部控制端').toString(),
          nativeTouchEndMs: (ev['lastAgentTouchEndMs'] as num?)?.toInt(),
        );
        break;
      case 'pauseChanged':
        final p = ev['paused'] == true;
        if (!mounted || !_busy) return;
        setState(() => _paused = p);
        _syncTaskProgress(p ? '已暂停（点「继续」恢复）' : '已继续运行', force: true);
        break;
      case 'islandCopy':
        final txt = (ev['text'] ?? '').toString();
        if (txt.isNotEmpty) {
          Clipboard.setData(ClipboardData(text: txt));
        }
        break;
      case 'openChat':
        if (mounted) _scrollToEnd();
        break;
      case 'autoPrompt':
        final t = (ev['text'] ?? '').toString().trim();
        if (t.isNotEmpty && mounted) {
          _sendText(t, const <String>[]);
        }
        break;
    }
  }

  DateTime? _lastIgnoredStopAt;

  bool _isUiStopSource(String source) {
    return source.contains('输入框') ||
        source == '灵动岛' ||
        source == '超级岛' ||
        source == '通知栏';
  }

  void _requestStop(String source, {int? nativeTouchEndMs}) {
    if (!_busy) return;
    // 防「自杀 / 误触停止」时间窗熔断：智能体刚执行完屏幕点击/滑动/输入后的 1.8 秒内，
    // 由输入框、灵动岛、超级岛、通知栏发来的首次停止指令极可能是模型误点了自己界面或审批弹窗关闭后的残影误触，
    // 自动忽略一次并继续任务；真实用户若想停止，1.8 秒后（或紧接着）再点一次即可立即生效，绝不卡死。
    // 注意：系统安全闸、内部强制中止等非 UI 按钮来源不在此列，照常立即停。
    if (_isUiStopSource(source)) {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final dartTouchMs =
          PhoneControl.lastAgentTouchAt?.millisecondsSinceEpoch ?? 0;
      final nTouch = nativeTouchEndMs ?? 0;
      final lastTouchMs = dartTouchMs > nTouch ? dartTouchMs : nTouch;
      // nativeTouchEndMs 在原生是「预计结束 + 500ms」，此处用统一窗口判断
      final inAgentTouchWindow =
          lastTouchMs > 0 && (nowMs - lastTouchMs).abs() < 1800 ||
              (lastTouchMs > nowMs && lastTouchMs - nowMs < 2500);
      if (inAgentTouchWindow) {
        final now = DateTime.now();
        if (_lastIgnoredStopAt == null ||
            now.difference(_lastIgnoredStopAt!).inSeconds >= 4) {
          _lastIgnoredStopAt = now;
          _syncTaskProgress('继续执行中（已拦截 1 次误触停止）', force: true);
          if (mounted) {
            ScaffoldMessenger.maybeOf(context)?.showSnackBar(
              const SnackBar(
                duration: Duration(seconds: 2),
                behavior: SnackBarBehavior.floating,
                content: Text('🛡️ 已拦截一次运行中的误触停止；如确需停止请再点一次'),
              ),
            );
          }
        }
        return;
      }
    }
    _cancel = true;
    _paused = false;
    _stopSource = source;
    for (final s in _activeApprovalSignals.values.toList()) {
      if (s.value == null) s.value = 'deny';
    }
    PhoneControl.updateTaskService('正在停止…',
        paused: false, overlay: store.floatingOverlayEnabled);
    setState(() {});
  }

  Future<void> _waitIfPaused() async {
    while (_paused && !_cancel) {
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
  }

  Future<void> _startTaskControls(String text) async {
    _taskToken = 'tk_${DateTime.now().millisecondsSinceEpoch}';
    _lastTaskProgress = text;
    _lastControlSyncAt = null;
    if (store.foregroundServiceEnabled) {
      await PhoneControl.startTaskService(
        token: _taskToken,
        text: text,
        overlay: store.floatingOverlayEnabled,
        miniWindow: store.taskMiniWindowEnabled,
      );
    } else if (store.floatingOverlayEnabled) {
      await PhoneControl.showTaskOverlay(text,
          paused: false, token: _taskToken);
    }
  }

  void _syncTaskServiceNow(String text) {
    if (store.foregroundServiceEnabled) {
      PhoneControl.startTaskService(
        token: _taskToken,
        text: text,
        overlay: store.floatingOverlayEnabled,
        miniWindow: store.taskMiniWindowEnabled,
      );
    } else if (store.floatingOverlayEnabled) {
      PhoneControl.updateTaskService(text, paused: _paused, overlay: true);
    }
  }

  void _syncTaskProgress(String text, {bool force = false, String? detail}) {
    if (!_busy) return;
    final now = DateTime.now();
    if (!force && _lastControlSyncAt != null) {
      final d = now.difference(_lastControlSyncAt!).inMilliseconds;
      if (d < 600) return;
    }
    _lastControlSyncAt = now;
    final label = _paused ? '⏸ $text' : text;
    _lastTaskProgress = label;
    if (mounted) setState(() {});
    if (store.foregroundServiceEnabled) {
      PhoneControl.updateTaskService(label,
          paused: _paused, overlay: store.floatingOverlayEnabled);
    } else if (store.floatingOverlayEnabled) {
      PhoneControl.updateTaskService(label, paused: _paused, overlay: true);
    }
    if (store.floatingOverlayEnabled && detail != null) {
      PhoneControl.updateTaskOverlay(label, paused: _paused, detail: detail);
    }
  }

  Future<void> _finishTaskRun() async {
    _taskToken = '';
    _paused = false;
    _steerInterrupt = false;
    await PhoneControl.stopTaskService(
        keepOverlay: !_cancel && store.floatingOverlayEnabled);
    // 灵动岛结果卡：任务自然完成或自然报错时弹出答案预览（用户主动停止时不打扰）
    if (!_cancel && store.floatingOverlayEnabled) {
      String? answer;
      for (final m in session.messages.reversed) {
        if (m.role == 'assistant' && m.content.trim().isNotEmpty) {
          answer = skydiveDoneAnswerText(m.content) ?? m.content.trim();
          break;
        }
      }
      if (answer != null && answer.isNotEmpty) {
        final isErr = answer.startsWith('⚠');
        PhoneControl.showIslandResult(
          text: answer,
          phase: isErr ? 'error' : 'done',
        );
      }
    }
    // AstroBox 手环消息联动：任务自然完成时把最终回答同步到手环（可在设置里关闭）
    if (!_cancel && store.watchAutoSync) {
      String? watchText;
      for (final m in session.messages.reversed) {
        if (m.role == 'user') break;
        if (m.role == 'assistant' && m.content.trim().isNotEmpty) {
          watchText = skydiveDoneAnswerText(m.content) ?? m.content.trim();
          break;
        }
      }
      if (watchText != null &&
          watchText.isNotEmpty &&
          !watchText.startsWith('⚠')) {
        unawaited(
            AstroBoxBridge.sendNotification(watchText).catchError((_) {}));
      }
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _lastTaskProgress = _cancel ? '任务已停止' : '任务已结束';
      });
    }
    if (_cancel) {
      final src = _stopSource.isEmpty ? '手动停止' : _stopSource;
      final last = session.messages.isEmpty ? null : session.messages.last;
      final already = last != null &&
          last.role == 'assistant' &&
          last.content.contains('⏹ 任务已停止');
      if (!already) {
        session.messages.add(ChatMessage(
          id: newId(),
          role: 'assistant',
          content: '⏹ 任务已停止（原因：$src）。如需继续可回复「继续」，下次也可以在运行中直接发消息插话纠偏。',
        ));
      }
      store.touch(session);
      if (mounted) setState(() {});
      _scrollToEnd();
      _stopSource = '';
    }
  }

  /// 统一确认：App 内弹窗 + 通知栏「允许 / 拒绝」按钮 + 30 秒倒计时自动拒绝，三端共享同一个状态。
  /// 返回 allow / turn / always / deny。
  Future<String> _confirmUnified({
    required String title,
    required List<String> lines,
    required String notifyBody,
    required String safetyLevel,
    bool allowTurn = false,
    bool allowAlways = false,
  }) async {
    final approvalId = 'ap_${newId()}';
    final signal = ValueNotifier<String?>(null);
    _activeApprovalSignals[approvalId] = signal;
    final completer = Completer<String>();
    void onSignal() {
      final v = signal.value;
      if (v != null && !completer.isCompleted) completer.complete(v);
    }

    signal.addListener(onSignal);
    if (store.notificationApprovalEnabled) {
      PhoneControl.notifyApproval(
        approvalId: approvalId,
        title: title,
        body: notifyBody,
        token: _taskToken,
      );
    }

    if (mounted) {
      final nav = Navigator.of(context, rootNavigator: true);
      // ignore: unawaited_futures
      nav
          .push(DialogRoute<String>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _ConfirmDialog(
          title: title,
          lines: lines,
          safetyLevel: safetyLevel,
          allowTurn: allowTurn,
          allowAlways: allowAlways,
          signal: signal,
          timeoutSeconds: 30,
        ),
      ))
          .then((v) {
        if (v != null && !completer.isCompleted) completer.complete(v);
      });
    }

    try {
      final r = await completer.future.timeout(
        const Duration(seconds: 34),
        onTimeout: () => 'deny',
      );
      return r;
    } finally {
      signal.removeListener(onSignal);
      _activeApprovalSignals.remove(approvalId);
      PhoneControl.cancelApprovalNotify(approvalId);
      // 不立即 dispose signal：弹窗退出动画期间 _ConfirmDialog.dispose 还需 removeListener。
    }
  }

  /// DSL 权限策略：把本次对话的权限档 + 手机操控确认策略合成为 allow / ask / deny
  String? _dslPolicyDecide(String verb, bool isPhone, bool readOnlyAction,
      String level, bool safetyAllowed) {
    final policy = store.policyFor(session);
    // 没有设置会话级覆盖且为默认档位时，沿用安全引擎原判定（含旧「始终允许工具」语义）
    if (session.permissionMode.isEmpty &&
        policy.mode == permWorkspace &&
        policy.phoneConfirm == phoneConfirmSensitive) {
      return null;
    }
    return policy.decide(
      level: level,
      safetyAllowed: safetyAllowed,
      isPhone: isPhone,
      readOnlyAction: readOnlyAction,
    );
  }

  DslExecutor _buildDslExecutor(
      {String progressPrefix = '',
      bool Function()? extraStop,
      bool includeSkillCallback = true}) {
    return DslExecutor(
      autoApproveAll: store.autoApproveAllTools,
      policyDecide: _dslPolicyDecide,
      confirm: _confirmDslAction,
      ask: _askDslQuestion,
      addMemory: (t) => store.addMemory(t),
      removeMemoryByKeyword: (k) => store.removeMemoriesByKeyword(k),
      shouldStop: () =>
          _cancel || _steerInterrupt || (extraStop != null && extraStop()),
      waitIfPaused: _waitIfPaused,
      onProgress: (s) => _syncTaskProgress('$progressPrefix$s'),
      runSkill: includeSkillCallback ? _runNamedSkill : null,
      runLocalTool: (tool, rawArgs) => runTool(
        tool,
        rawArgs,
        store: store,
        skillRunner: _runNamedSkill,
        switchGuard: _guardToolSwitch,
      ),
      guardAction: _guardDslAction,
      switchGuard: _guardToolSwitch,
    );
  }

  /// 本地连续回放技能宏：独立 DslExecutor（幂等缓存隔离），全程复用当前任务的安全确认、
  /// 暂停门控、插话/停止回调与 90 秒总预算保护；完成后汇总每步结果与最后一张截图。
  Future<Map<String, dynamic>> _runNamedSkill(
      String name, Map<String, String> args) async {
    final sk = store.findSkill(name);
    if (sk == null) {
      return {
        'ok': false,
        'code': 'E02',
        'error': '找不到技能「$name」。请先用 skill_list 或 call skill_list 查看已有技能名。'
      };
    }
    if (!sk.enabled) {
      return {
        'ok': false,
        'code': 'E02',
        'error': '技能「${sk.title}」已被停用（可在 记忆/技能 页重新开启）'
      };
    }
    late final SkillRunPermit permit;
    try {
      permit =
          await SkillRunPermit.open(sk, args, () => store.findSkill(sk.id));
    } on FormatException catch (e) {
      return {'ok': false, 'code': 'E01', 'error': e.message};
    } catch (_) {
      return {
        'ok': false,
        'code': 'E07',
        'error': '技能已停用、更改或隔离，或隔离状态无法核实。请在技能隔离页复核。'
      };
    }
    final batch = permit.batch;
    final budget = Stopwatch()..start();
    final inner = DslExecutor(
      autoApproveAll: store.autoApproveAllTools,
      policyDecide: _dslPolicyDecide,
      confirm: _confirmDslAction,
      ask: _askDslQuestion,
      addMemory: (t) => store.addMemory(t),
      removeMemoryByKeyword: (k) => store.removeMemoriesByKeyword(k),
      shouldStop: () =>
          _cancel ||
          _steerInterrupt ||
          !mounted ||
          permit.revoked ||
          budget.elapsedMilliseconds > 90000,
      guardAction: _guardDslAction,
      switchGuard: _guardToolSwitch,
      waitIfPaused: _waitIfPaused,
      onProgress: (s) => _syncTaskProgress('[技能·${sk.title}] $s', force: true),
    );
    final res = await inner.submit(batch,
        id: 'skill_${sk.id}_${DateTime.now().millisecondsSinceEpoch}');

    final stepResults = <String>[];
    for (var i = 0; i < res.acks.length && i < batch.actions.length; i++) {
      final a = res.acks[i];
      stepResults.add(
          '${i + 1}.${a.isOk ? "✓" : "✗"} ${describeDslAction(batch.actions[i])}${a.isOk ? "" : "(${a.code})"}');
    }
    final failed = res.acks.where((a) => !a.isOk).toList();
    final ok = failed.isEmpty && res.acks.length == batch.actions.length;
    final doneOk = res.acks.where((a) => a.isOk).length;

    String? shotPath;
    Map<String, dynamic> shotDetail = const {};
    for (final a in res.acks.reversed) {
      final p = a.detail['shot'];
      if (p is String && p.isNotEmpty) {
        shotPath = p;
        shotDetail = a.detail;
        break;
      }
    }

    final cancelled =
        _cancel || _steerInterrupt || res.acks.any((a) => a.code == 'E11');
    final summary = ok
        ? '技能「${sk.title}」本地回放完成（$doneOk/${batch.actions.length} 步全部成功，未额外消耗模型轮次）'
        : (cancelled
            ? '技能「${sk.title}」已中断（已完成 $doneOk/${batch.actions.length} 步，可查看当前截图后决定下一步）'
            : '技能「${sk.title}」在第 ${res.acks.length} 步停止（成功 $doneOk/${batch.actions.length} 步）：${failed.isNotEmpty ? (failed.first.detail['error'] ?? failed.first.code) : "未执行完"}');
    store.recordSkillRun(sk.id, ok: ok);

    return {
      'ok': ok,
      'resolved_name': sk.name,
      'title': sk.title,
      'done': doneOk,
      'total': batch.actions.length,
      'summary': summary,
      if (!ok)
        'error': failed.isNotEmpty
            ? (failed.first.detail['error'] ?? failed.first.code).toString()
            : summary,
      if (!ok && failed.isNotEmpty) 'code': failed.first.code,
      'cancelled': cancelled,
      'step_results': stepResults,
      if (shotPath != null) 'last_shot': shotPath,
      if (shotDetail['w'] != null) 'w': shotDetail['w'],
      if (shotDetail['h'] != null) 'h': shotDetail['h'],
      if (shotDetail['x'] != null) 'x': shotDetail['x'],
      if (shotDetail['y'] != null) 'y': shotDetail['y'],
    };
  }

  // ---------- 组装请求 ----------

  String _systemPrompt() {
    final now = DateTime.now();
    final nowStr =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')} '
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
    // 预设为 chat / 伙伴：不挂工具、不操作手机，用精简的纯聊天提示词
    if (!presetUsesTools(session.preset)) {
      return '你是运行在用户手机上的 Lumo。当前时间：$nowStr。'
          '回答用简体中文，简洁、自然。'
          '本次对话预设为「${presetTitle(session.preset)}」：不调用任何工具、不查看也不操作手机，直接回答。'
          '${presetPromptAddon(session.preset) ?? ''}'
          '${store.memoryPromptBlock()}';
    }
    return '你是运行在用户手机上的Lumo「Lumo」。'
        '当前时间：$nowStr。'
        '回答用简体中文，简洁、直接、可执行；需要算数或查时间时调用工具，不要凭空编造。'
        '涉及代码时用 Markdown 代码块。'
        '需要操作手机（看屏幕、点击、滑动、输入文字、返回/回桌面、打开应用）时，调用 phone_* 工具：'
        '先 phone_screen 看当前屏幕上的文字和坐标，再用 phone_tap / phone_tap_text / phone_input / phone_swipe / phone_global / phone_open_app 操作，'
        '每次操作后再 phone_screen 确认结果；只做用户要求的事，遇到支付、删除、发送消息等敏感操作要先向用户说明并等待确认。'
        '【打开应用直接做】用户说「打开 / 启动 / 进入 / 切换到 XX」就是明确点名：立刻调用 phone_open_app（app 填用户说的名字，可用简称/别名/包名）去试，严禁先反问用户「要打开哪个」「是不是 XX」「要不要打开」。返回找不到或匹配到多个应用时，自己换名称/包名，或按返回的候选列表挑最贴近用户说法的那个继续 phone_open_app（最多试 4 次），只有全部尝试都失败才向用户说明。'
        '【防乱切应用铁律】未经用户明确点名要求，严禁用 phone_open_app 打开其他无关 App（尤其不要因为用户说「完成练习/做题/答题」或发了练习截图就自行跳到学习通！用户发截图让你做题时直接看图给出答案），也不要随意用 phone_global 执行 home 回桌面或 recents 最近任务。若用户说「去发截图给他那个 / 刚才那个应用」，才切回用户之前所在的那个应用。'
        '手机上的 NetPen 手机版（代理分流工具）已装好 netpen_* 插件工具：查本机分流用 netpen_status，开关本机分流用 netpen_vpn，改域名分流规则用 netpen_rules，设置被接管的应用用 netpen_app；'
        '管理已配对电脑上的 NetPen 用 netpen_remote_status / netpen_remote_service / netpen_remote_upstream / netpen_remote_rules / netpen_remote_log（netpen_remote_service 的 stop / netfix / uninstall 必须先经用户同意）。'
        '如果 netpen_* 返回连不上插件（127.0.0.1:8799），先用 phone_open_app 打开「NetPen 手机版」并等 1~2 秒再重试。'
        '【记忆规则】下方【长期记忆】是你跨对话记住的信息，请遵循。当用户说「记住……」「以后都……」「忘掉……」，或你总结出稳定有用的用户偏好、环境事实、操作经验教训时，主动调用 memory_save 保存（一句话，简洁明确）或 memory_forget 删除；不要重复保存已有条目，不要保存密码或 API 密钥。'
        '【斗地主】如果用户让你打欢乐斗地主，出牌思路和叫/抢地主判断优先调用 doudizhu_hint 工具获取本地牌理建议（保炸弹、不拆顺、农民配合、防报单），再结合屏幕坐标操作，不要乱点加倍/超级加倍/明牌。'
        '【外脑协作】已接入 ask_workbuddy 工具（手机上的 WorkBuddy App，界面驱动无需 API Key）：【仅当用户明确要求时才调用】只有当用户明确说「问 WorkBuddy」「让 WorkBuddy 思考/回答」「调用 ask_workbuddy」「用外脑」时才调用它（参数 question 写清问题与期望格式）；严禁因为觉得问题复杂或要深度思考就自行调用它（避免界面切到 WorkBuddy 来回跳）。它会短暂切到 WorkBuddy 界面再自动切回调用前的前台应用。'
        '${presetPromptAddon(session.preset) ?? ''}'
        '${store.skillsPromptBlock()}'
        '${store.memoryPromptBlock()}';
  }

  // 本机 OCR 文字回执缓存：同一张截图/附图只识别一次（key = 路径|偏移）
  final Map<String, String> _ocrReceiptCache = <String, String>{};

  /// 给不支持图片输入的纯文本模型生成「截图文字回执」（ML Kit 中文+拉丁 OCR）。
  /// [ox]/[oy] 为裁剪截图的屏幕偏移。失败/超时返回可读的错误提示，不会阻塞任务。
  Future<String> _ocrReceiptFor(String path, {int ox = 0, int oy = 0}) async {
    final key = '$path|$ox|$oy';
    final hit = _ocrReceiptCache[key];
    if (hit != null) return hit;
    String out;
    try {
      final raw = await PhoneControl.ocrImage(path);
      out = formatOcrReceipt(raw, ox: ox, oy: oy);
    } catch (e) {
      out = '〔OCR 不可用〕$e（当前模型不支持图片输入，看不到截图内容）';
    }
    if (_ocrReceiptCache.length > 60) _ocrReceiptCache.clear();
    _ocrReceiptCache[key] = out;
    return out;
  }

  Future<List<Map<String, dynamic>>> _buildApiMessages({
    String? system,
    bool includeImages = true,
    int keepLastImageMsgs = 0,
    int dslKeepRecentMsgs = 0,
  }) async {
    final out = <Map<String, dynamic>>[
      {'role': 'system', 'content': system ?? _systemPrompt()},
    ];
    // DSL 长任务（几十轮看截图点坐标）只保留首条任务指令 + 最近若干条消息，
    // 避免几十段旧回执 JSON 越滚越大拖慢每次请求，导致游戏倒计时内回不来。
    var startIdx = 0;
    if (dslKeepRecentMsgs > 0 &&
        session.messages.length > dslKeepRecentMsgs + 1) {
      startIdx = session.messages.length - dslKeepRecentMsgs;
      final first = session.messages.first;
      if (!first.streaming && first.role == 'user') {
        out.add({'role': 'user', 'content': first.content});
      }
    }
    // 只给最近 keepLastImageMsgs 条带图消息附图（DSL 的 shot 截图回传用）：
    // 历史里的旧截图不再重复上传，避免请求体越滚越大；<=0 表示不限（普通模式）。
    final keepIdx = <int>{};
    if (includeImages && keepLastImageMsgs > 0) {
      final idx = <int>[];
      for (var i = 0; i < session.messages.length; i++) {
        final m = session.messages[i];
        if (!m.streaming && m.role == 'user' && m.images.isNotEmpty) idx.add(i);
      }
      keepIdx.addAll(idx.length > keepLastImageMsgs
          ? idx.sublist(idx.length - keepLastImageMsgs)
          : idx);
    }
    for (var i = startIdx; i < session.messages.length; i++) {
      final m = session.messages[i];
      if (m.streaming) continue;
      // 报错横幅、「任务已停止」提示属于过程噪音：保留给用户看，但不喂给模型污染后续判断
      if (isNonContextNoiseMessage(m)) continue;
      if (m.role == 'user') {
        final useImages = includeImages &&
            m.images.isNotEmpty &&
            (keepLastImageMsgs <= 0 || keepIdx.contains(i));
        if (!useImages) {
          var content = m.content;
          // 纯文本模型（不支持图片输入）的普通对话：把用户附图做本机 OCR 附在文字后面，
          // 否则模型只能看到「用户发了图片」却完全不知道题目内容。DSL 模式由系统提示词统一附带 OCR。
          if (!includeImages &&
              dslKeepRecentMsgs == 0 &&
              m.images.isNotEmpty &&
              !m.content.startsWith('〔') &&
              !m.content.contains('〔本机 OCR')) {
            final ocrBlocks = <String>[];
            for (final p in m.images) {
              ocrBlocks.add(await _ocrReceiptFor(p));
            }
            content = '${m.content.trim()}\n${ocrBlocks.join('\n')}';
          }
          out.add({'role': 'user', 'content': content});
        } else {
          final parts = <Map<String, dynamic>>[];
          if (m.content.trim().isNotEmpty) {
            parts.add({'type': 'text', 'text': m.content});
          }
          for (final p in m.images) {
            final f = File(p);
            if (!await f.exists()) continue;
            final bytes = await f.readAsBytes();
            final ext = p.toLowerCase().endsWith('.png') ? 'png' : 'jpeg';
            parts.add({
              'type': 'image_url',
              'image_url': {
                'url': 'data:image/$ext;base64,${base64Encode(bytes)}'
              },
            });
          }
          out.add({
            'role': 'user',
            'content': parts.isEmpty ? m.content : parts,
          });
        }
      } else if (m.role == 'assistant') {
        out.add(buildAssistantApiMessage(m));
      } else if (m.role == 'tool') {
        out.add({
          'role': 'tool',
          'tool_call_id': m.toolCallId ?? 'call_unknown',
          'content': m.content,
        });
      }
    }
    return out;
  }

  // ---------- Skydive DSL v2 模式 ----------

  /// 去掉模型偶尔包在 DSL 外面的 markdown 代码块围栏
  String _stripDslFence(String s) {
    var t = s.trim();
    if (t.startsWith('```')) {
      t = t.replaceFirst(RegExp(r'^```[a-zA-Z0-9_-]*[ \t]*\r?\n?'), '');
      final end = t.lastIndexOf('```');
      if (end >= 0) t = t.substring(0, end);
      t = t.trim();
    }
    return t;
  }

  /// 解析模型输出的 DSL：先按标准解析；若失败，自动剥离模型写在动作前后的中文分析/思考说明再试，
  /// 但绝不偷删尾部真正的 DSL 动作。
  ({DslBatch? batch, String? err, int? pos}) _parseDslSmart(String raw) {
    final t = raw.trim();
    try {
      return (batch: DslParser.parse(t), err: null, pos: null);
    } on DslError catch (e) {
      String? candidate;
      final verbStart = RegExp(
          r'(?:^|[\n;])\s*(tap|press|swipe|type|key|scroll|open|wait|ask|done|noop|call|shot|screenshot|remember|ddz|skill)\b');
      final m = verbStart.firstMatch(t);
      if (m != null) {
        final idx = t.indexOf(m.group(1)!, m.start);
        if (idx > 0) candidate = t.substring(idx).trim();
      }
      final verbLine = RegExp(
          r'^\s*(tap|press|swipe|type|key|scroll|open|wait|ask|done|noop|call|shot|screenshot|remember|ddz|skill)\b');
      final bases = <String>[t, if (candidate != null) candidate];
      for (final base in bases) {
        var b = base.replaceAll('```', '').trim();
        for (var attempt = 0; attempt < 8; attempt++) {
          try {
            final parsed = DslParser.parse(b);
            if (parsed.actions.isNotEmpty) {
              return (batch: parsed, err: null, pos: null);
            }
          } on DslError {
            // 继续尝试截掉末尾非 DSL 的说明尾巴
          }
          final cutSemi = b.lastIndexOf(';');
          final cutNl = b.lastIndexOf('\n');
          final cut = cutSemi > cutNl ? cutSemi : cutNl;
          if (cut <= 0) break;
          final tail = b.substring(cut + 1).trim();
          if (tail.isEmpty || verbLine.hasMatch(tail)) break;
          b = b.substring(0, cut).trim();
        }
      }
      return (batch: null, err: e.message, pos: e.position);
    } catch (e) {
      return (batch: null, err: '$e', pos: null);
    }
  }

  /// 部分模型（尤其关闭思考时的 deepseek-flash）会输出 DeepSeek 原生工具调用格式：
  /// <｜DSML｜invoke name="open"><｜DSML｜parameter name="app">com.xxx</｜DSML｜parameter></｜DSML｜invoke>
  /// 这里把它尽力转换成普通 DSL 批次，转不了就返回 null 交给原有 E01 纠错流程。
  String? _tryConvertDsml(String raw) => tryConvertDsmlScript(raw);

  /// DSL 模式的 system prompt：规则 + 当前 UI 快照（seq / hash / @nX 节点表）
  /// [attachmentOcr]：纯文本模型时，用户附图的本机 OCR 文字（见 _runDslLoop），会附在提示词里。
  String _dslSystemPrompt(UiSnapshot snap, {String attachmentOcr = ''}) {
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final hasImgNow = _taskUserHasImages ||
        session.messages.any((m) =>
            m.role == 'user' &&
            !m.content.startsWith('〔') &&
            m.images.isNotEmpty);
    final ansIntent =
        hasImgNow || _looksLikeAnswerQuestion(_userInstructionText);
    // 用户明确点名的 App：优先看最新指令；只有最新一句是「作答/继续/做完」这类短跟进时，
    // 才沿用本会话最近原话里的点名（避免把很久以前提过的 App 当成本轮目标）。
    var namedApp = detectExplicitAppMention(_userInstructionText);
    if (namedApp == null) {
      final cur = _userInstructionText.trim();
      final isFollowUp = cur.length <= 12 ||
          RegExp(r'(作答|继续|接着|做完|继续做|开始做|做吧|好的|来吧)').hasMatch(cur);
      if (isFollowUp) {
        namedApp = detectExplicitAppMention(_guardContextText) ??
            extractOpenRequestApp(_guardContextText);
      }
    }
    // 用户说「打开 XX」时，哪怕 XX 不在强别名表里（如「打开设置」「打开WPS」「打开高德」），也算明确点名
    namedApp ??= extractOpenRequestApp(_userInstructionText);
    final lastExtHint = _fgLastExternalPkg.isNotEmpty
        ? '用户切到Lumo之前正在使用的外部应用是：${_fgLastExternalLabel.isEmpty ? _fgLastExternalPkg : _fgLastExternalLabel}（包名 ${_fgLastExternalPkg}）。'
            '如果用户说的「发截图给他那个 / 刚才那个 / 原来那个 App」是指它，请执行 open "${_fgLastExternalPkg}"。'
        : '';
    final selfFrontBlock = snap.pkg == 'com.pocketagent.pocket_agent'
        ? '【当前前台是Lumo自身页面（包名 com.pocketagent.pocket_agent）】这通常是因为用户刚在这里发给了你题目/练习截图或指令，或正在查看你的回答。\n'
            '【本页铁律】严禁 tap / press / type / swipe 本机聊天页面（防误触停止按钮与输入框；本机界面的坐标动作已被保护性拦截，不要反复重试）。\n'
            '${namedApp != null ? '【用户已点名 App「$namedApp」】用户明确点名了「$namedApp」：只要任务需要看/操作「$namedApp」里的内容（例如练习在「$namedApp」里、或用户说「完成$namedApp的练习/作答/继续」），立刻用 open "$namedApp" 打开它，切过去后按快照、截图（或 OCR 文字）继续操作；不要停在 Lumo 里反复说看不到屏幕或做不到，也不要被「直接作答优先」规则挡住。只有任务纯靠文字/图片就能直接回答时才直接 done。\n' : (ansIntent ? '【直接作答优先·严禁乱切 App】用户是在Lumo里给你发题/发截图（或给了一段练习文字）让你完成练习：请直接看懂用户消息里的图片与文字内容（看不到图片时看系统附带的 OCR 文字），直接作答并用 done "完整答案与简要解析" 收尾汇报！除非用户明确点名了要去哪个 App 操作，否则严禁打开学习通或任何其他 App！\n' : '')}'
            '只有当用户明确点名了目标 App（如「打开微信」「去学习通」「去豆包」）时，才用 open 打开那个用户明确指定的应用。用户说「打开/启动/进入 XX」时直接 open "XX" 去试，不要反问。严禁把「练习 / 作业 / 答题」自动联想成打开学习通！$lastExtHint\n'
        : '【当前前台包名】${snap.pkg}（当前已是非Lumo的应用页面，请优先在当前应用内完成任务，不要无故 open 跳到其他无关 App）。\n';
    return '$selfFrontBlock'
        '${attachmentOcr.isNotEmpty ? attachmentOcr : ''}'
        '【纯 DSL 无标签铁律】严禁输出 DSML、XML 标签或任何 < > 尖括号包裹的调用标签，只输出干净的 DSL 动词文本（直接写 open / shot / tap @nX / done）。\n'
        '你是运行在用户手机上的Lumo「Lumo」，本次通过 Skydive DSL v2 操作手机。'
        '当前时间：${now.year}-${two(now.month)}-${two(now.day)} ${two(now.hour)}:${two(now.minute)}。\n'
        '【输出规则】每次回复只输出一个 DSL 动作批次：纯文本，一行或多行动作，不要 markdown 代码块、不要解释、不要 JSON。'
        '【零废话硬约束】严禁输出任何思考过程、手牌分析或中文说明文字，一行都别写——只写 DSL 动作本身（每批最多 5 个动作），最终汇报一律放进 done 的引号里。'
        '系统会解析并执行它，然后把「〔Skydive 回执〕」和新的屏幕快照发给你。'
        '不需要操作手机、或任务完成时，用 done "回答或说明" 收尾（done 里的文本就是给用户看的最终回答）。\n'
        '【DSL v2 语法】\n'
        '- 动词：tap / press / swipe / type / key / scroll / open / wait / ask / done / noop / call / shot / remember / ddz / skill\n'
        '- shot：截取当前屏幕（不需要参数，可加 ttl=毫秒；可加 rect=(x1,y1,x2,y2) 只截屏幕上这一块，屏幕像素、左上右下）。'
        '回执会带 {"shot":"图片路径","w":图宽,"h":图高,"x":图左上角在屏幕的x,"y":图左上角在屏幕的y,"full_w":屏幕宽,"full_h":屏幕高,"seq":快照seq,"hash":"快照hash"}，'
        '并把截图作为图片发给你。全屏截图时 x=y=0、w×h 就是屏幕宽高，图上像素与屏幕坐标 1:1 对应；用 rect 裁剪时，屏幕坐标 = 图上坐标 + (x,y)。\n'
        '- shot 什么时候用：无障碍快照里几乎没有可读节点时（例如 Unity 游戏、SurfaceView、视频或画布自绘界面，整个屏幕只有 1 个节点），'
        '先 shot 单独发一批，下一轮看着截图用坐标操作：tap (x,y) / swipe (x1,y1) -> (x2,y2)（坐标必须在 full_w×full_h 之内，横屏时 full_w>full_h）。'
        '牌桌类游戏可以先全屏 shot 看整体，再用 shot rect=(x1,y1,x2,y2) 裁一块（手牌、牌桌中央、倍数/剩余牌等小字）看得更清楚。'
        '如果回执里出现 "reused":true，表示距上次截图不到 0.7 秒且区域相同、复用了刚拍的图（隔几秒的正常操作后 shot 都会拍新图）。'
        '- wait 毫秒：等待指定毫秒数，范围 0~5000（例如 wait 1500 表示等 1.5 秒，wait 800 表示 0.8 秒）。\n'
        '- 如果回执里出现「〔本机 OCR 文字…〕」：说明当前模型不能直接看图，系统已把截图/图片里的文字按行识别出来，每行前面 (x,y) 是该行文字中心点在屏幕上的大致坐标。'
        '请按 OCR 文字理解屏幕内容：要点击某行文字/按钮可直接 tap (x,y)；答题时按 OCR 文字作答，个别字识别有误按上下文纠正；不要因为「看不到图片」就放弃、让用户手打题目或直接 done 说看不到。\n'
        '- 如果回执写「〔OCR 未识别到文字〕/〔OCR 不可用〕」：说明这张图里读不出文字，可换个方式（如看无障碍快照 @nX、或 done 说明需要用户协助）；不要重复对同一张图无限 shot。\n'
        '【实时游戏 / 限时回合操作要点】（欢乐斗地主新手场出牌倒计时只有 10 秒，拖 2 个回合没出手就会被系统强制托管接管）\n'
        '【防超时铁律】轮到鲨鱼出牌时：如果上一条回执（shot 或 ddz 自带的新图）已经看清手牌和要压的牌，**直接发一条 ddz 出手**，不要先 shot 再 ddz 白白多花一轮！ddz 的回执里已经自动附带了执行后的最新截图，**不要再单独发 shot 去确认同一次出牌**。桌面弹窗除外，其他时刻绝不单发重复 shot。\n'
        '1. 极速决策（用 ddz 本地牌理引擎出牌和叫地主，不再用「提示」按钮）：你负责从最新截图认清手牌、桌上刚出的牌、角色和剩牌数填进 ddz 参数，本地引擎负责专业出牌思路（保炸弹王炸、不拆整顺、农民不顶队友大牌、防地主报单）并自动点完牌、点出牌按钮、回传新截图。严禁点「提示」按钮，严禁自己拍脑袋选牌。严禁逐张罗列思考过程，直接输出 DSL。\n'
        '- ddz 出牌格式（参数用 | 分隔，写在英文双引号里，单独成批不要和 tap 混发）：\n'
        '  ddz "hand=大王 2 2 A K Q J 10 9 8 7 6 5 4|last=K K|role=farmer|lz=12|mate=15|last_from=opp|fx=620|lx=1780|cy=800|play=1568,595|pass=832,595"\n'
        '  参数规则（示例数字仅为格式示意，必须按当前最新截图读取）：\n'
        '  · hand=手牌按屏幕从左到右顺序空格分隔（大王 小王 2 A K Q J 10 9 8 7 6 5 4 3，一张不漏按实际张数写）；\n'
        '  · 【别把牌桌装饰当对手出牌】右上角记牌器最右边那 3 张亮出的底牌（例如 2 K 5）是亮底牌，永远不是对手刚出的牌；顶部一排「大王 小王 2 A K Q J...」配数字的格子是记牌器统计表，也不是牌；你自己刚出的牌在牌桌中央偏下（y≈520~660）且牌角带橙色身份标签。last 只能取自对手打出的牌摊（左中 x≈830 或右中 x≈1560 附近最新的一手），不要把底牌、记牌器或你自己的牌填进 last！\n'
        '  · 【先看底部按钮判断轮没轮到你】屏幕中部偏下（y≈595）出现了「提示」和「出牌」黄色按钮，才说明轮到鲨鱼出牌：若同时有「不出」按钮就是要压牌（填 last=对手要压的那一手），若没有「不出」按钮而是「提示」在左「出牌」在右的自由出牌按钮组，就是轮到你自由出牌（必须写 last=free）！如果底部还没有「提示/出牌」按钮，说明还在对手回合或叫牌/加倍阶段，绝不要发普通出牌 ddz！\n'
        '  · 【last 填写细则】last=要压的那一手牌（对子写 K K、连对写 3 3 4 4、三张带写 8 8 8 5、顺子写全 3 4 5 6 7、炸弹写 9 9 9 9、三不带写 8 8 8；**不要把左家和右家先后出的两摊牌拼成一串**，两家都出了牌时只填最后出的那一手）。自由出牌写 last=free 且不传 pass；若确实有「不出」按钮但拿不准 last 或这手不想压，可写 force=pass 并传 pass=不出按钮坐标。\n'
        '  · role=farmer（农民）或 landlord（地主）；lz=地主名牌旁蓝色框的剩余张数；mate=农民填队友剩牌数、地主填两个对手里较少的剩牌数；last_from=上一手是队友出的写 mate，对手出的写 opp（自由出牌可省略）；\n'
        '  · fx=最左边那张手牌**左上角顶部数字（如 2 或「大王」字样）中心的 X**，lx=最右边那张手牌**左上角顶部数字（如 3）中心的 X**（每张牌只看左上角露出的那个数字横坐标！不要填整张牌的宽度中心）；cy=手牌中部点牌 Y（横屏填 800 左右，必须大于 650）；play=当前黄色「出牌」按钮中心 x,y（自由出牌时出牌按钮会左移，必须看最新截图）；pass=当前「不出」按钮中心 x,y（仅屏幕上有「不出」按钮时传）。\n'
        '  · 回执会直接带回 {action:"play"或"pass", reason:"出牌思路", tapped:true/false, shot:"出牌后最新截图"}。看到新截图确认牌已打出或已不出后，等下一次轮到你再发下一条 ddz；如果 tapped=false 且 next 提示缺参数，按提示补齐坐标重发 ddz。只想拿思路不自动点可加 exec=0。\n'
        '  · 若 ddz 返回 ok:false 说 last 不是合法牌型：多半是把底牌/两摊牌拼一起了，按上面规则改对（或写 last=free）再发；实在压不起且有「不出」按钮就传 force=pass 加 pass=x,y。\n'
        '  · 叫地主/抢地主阶段：发 ddz "mode=bid|hand=手牌...|btn=叫地主或抢地主按钮x,y|btn_no=不叫或不抢按钮x,y"。引擎给出 bid=grab（叫/抢）或 no_grab/caution（不叫/不抢），本机严格按结论点对应按钮（结论是不抢时绝不会碰你的 btn，会去点 btn_no）。\n'
        '2. 单批动作精简：非 ddz 的界面点击（关弹窗、点开始游戏、点继续游戏）单批最多 5 个动作；出牌和叫地主决策一律用单条 ddz 完成，不要手动连点 6~8 个手牌坐标凑牌型。\n'
        '3. 动态读按钮坐标：所有 tap 按钮坐标必须按最新截图里看到的按钮文字位置来点，严禁套用上一轮的固定坐标。\n'
        '4. 加倍/明牌阶段防误触（极重要，违反一次可能直接输光几千豆）：只要最新截图里出现「加倍 / 超级加倍 / 明牌 / 不加倍」这组按钮，本批只能发 `wait 1000 ; shot`（**禁止任何 tap、禁止任何 ddz，尤其禁止 mode=bid 传 btn**！倒计时走完系统会自动按不加倍处理）。阶段刚切换还没看清牌型/按钮时也先 wait 500 ; shot。\n'
        '5. 先关弹窗再操作、被托管先取消托管：如果截图手牌上方出现黄色「取消托管」按钮（说明前序回合超时触发了系统托管），必须先 tap 点掉「取消托管」（按最新截图读它的位置，一般在底部居中），把牌权拿回来再继续出牌！每次看截图先检查有没有盖在牌桌上的弹窗（个人信息、分享海报、对局宝典、爱心补助、星星返还、退出确认、设置等）。有弹窗必须先点弹窗右上角的 X 把它关掉（广告/补助类弹窗不要点「观看领取 / 返还星星 / 前往」等按钮），关弹窗的 tap 可和后续动作放一批；不要在有弹窗时去点被挡住的牌或按钮，也不要去点对手或队友的头像（会打开对方个人信息弹窗）。如果赢了后弹出写「我已连胜 N 局」的绿色分享海报，点海报右上方黑色区域里的白色 X（横屏约 2016,118）关闭，再点底部黄色「继续游戏」。\n'
        '6. 严禁误触危险区：不要点左上角返回箭头、右上角「托管 / 更多 / 设置 / 回放」图标、结算页顶栏的「回放 / 换桌 / 分享」按钮、玩家头像、底部聊天或储豆罐图标。点手牌时点牌面中下部，点按钮点正中心。若底部出现「第 x/xx手」进度条或右上出现「举报 / 收藏」，说明你误进了录像回放，立刻发 key BACK 或点左上角返回箭头退出回放回到牌桌。\n'
        '- remember "一句话"：写入长期记忆（跨对话保留，后续对话和 DSL 任务都会自动带上）。用户说「记住……」，或你总结出以后还会用到的偏好/经验教训（如某游戏不要点哪个按钮、弹窗怎么关）时主动记一条；不要重复记忆已有内容，不要记密码或 API 密钥。\n'
        '7. 打多局严格数结算页（防多打）：只有底部带黄色「继续游戏」按钮的深蓝/金色「胜利 / 失败」最终结算页（有三方豆子加减数字的那页）才算打完一局；连胜海报不是结算页，先点海报右上方白色 X 关掉再看底下是不是结算页。如果任务指定打 N 局：前 N-1 次看到结算页点「继续游戏」开下一局；第 N 次看到结算页立刻调用 done 汇报每局结果和欢乐豆变化，绝对不要再点「继续游戏」（一点就会又开一局）。\n'
        '- call <工具名> ["参数JSON"]：调用本地插件工具（不需要读屏）。NetPen 手机版插件工具：'
        'netpen_status（查本机分流状态）；netpen_vpn {"on":true|false}（开关本机分流）；'
        'netpen_rules {"domain":"*.openai.com","policy":"proxy|direct|block"} 改一条规则，或 {"rules":"整段规则"} 整段替换；'
        'netpen_app {"package":"com.tencent.mm","policy":"proxy|direct|block|remove"}（设置被接管的应用）；'
        'netpen_remote_status（查已配对电脑上的 NetPen 状态与加速器列表）；'
        'netpen_remote_service {"action":"start|stop|netfix|uninstall","confirm":true}（控制电脑上的 NetPen 服务，stop/netfix/uninstall 必须先问过用户再把 confirm 写成 true）；'
        'netpen_remote_upstream {"key":"自由猫"} 或 {"socks":"127.0.0.1:7897"}（切换电脑上游）；'
        'netpen_remote_rules（不带参数读取电脑规则；{"content":"整份内容"} 保存并应用）；netpen_remote_log {"tail":100}。\n'
        '- call 的例子（参数 JSON 必须写成转义了双引号的字符串，没参数就省略）：\n'
        '  call netpen_status\n'
        '  call netpen_vpn "{\\"on\\":true}"\n'
        '  call netpen_rules "{\\"domain\\":\\"*.openai.com\\",\\"policy\\":\\"proxy\\"}"\n'
        '- 如果 call netpen_* 的回执说连不上 127.0.0.1:8799（needs_open_app），先 open "com.netpen.mobile" 再 wait 1000，然后重新 call。\n'
        '- 外脑工具 ask_workbuddy（手机上的 WorkBuddy App 界面驱动慢思考外脑，无需 API Key）：用 call ask_workbuddy "{\\"question\\":\\"写清问题与期望格式\\"}" ttl=60000 调用。【外脑协作】当用户明确说「问 WorkBuddy」「让 WorkBuddy 回答/思考」「调用 ask_workbuddy」「用外脑」时才调用它；严禁自行因为觉得需要深度思考就调用它（避免界面切来切去）。注意：call ask_workbuddy 必须单独成批发（一批里只放这一条 call，不要和 shot/tap/open/wait 等混在同一批，因为它会短暂切到 WorkBuddy 再自动切回导致同批后续屏幕快照失效）；拿到回执 JSON 里的 reply 后，直接用 done "把 reply 整理给用户的回答" 收尾汇报。\n'
        '- 选择器：@n12（快照节点 id）；#"resource-id"；"精确文本"；~"正则"；(x,y) 坐标\n'
        '- 修饰符：ttl=毫秒  at=快照seq  hash="快照hash"  expect="验证文本"  retry=0..3（仅 tap）  dur=毫秒  dir=up|down|left|right step=像素（仅 scroll）  then=ENTER|BACK|TAB（仅 type）\n'
        '- skill "技能名|key=value"：本地直接回放已保存的技能宏（一整段固定流程本机连续跑完并返回步骤结果和最后截图，零模型往返；单独成批发，参数用 | 分隔写在英文双引号内；无参数就写 skill "技能名"）。\n'
        '- 用户中途发来的「〔用户插话〕...」消息优先级最高：如果任务方向冲突以插话要求为准，立刻调整下一步 DSL，不要机械继续做插话前的事；E11 回执若因插话中断，也优先看用户最新消息。\n'
        '- 各动词允许的修饰符：tap→ttl/at/hash/expect/retry；press→dur/ttl/at/hash；swipe→dur/ttl/at/hash；type→ttl/at/hash/then；key→ttl；scroll→dir/step/ttl/at/hash；open→ttl；wait→无；ask→ttl；shot→ttl/rect；remember→无；ddz→ttl（参数串整体写在双引号里）。expect 只有 tap 支持，不要给 open/swipe 等加 expect；shot 不带选择器或文本（只写 shot / shot ttl=2000 / shot rect=(100,300,980,900)）。\n'
        '- open "应用名称或包名"：打开指定应用（如 open "微信"）。【用户要求「打开/启动/进入/切换到某应用」时立刻执行】直接把用户说的名字填进 open 去试（中文名、简称、英文名、包名都行）；回执说找不到/匹配到多个/被拦，就自己换下一个名称或包名继续 open（最多试 4 次；匹配到多个时从回执候选里选最贴近用户说法的一个，用候选 label 或包名再 open）；**严禁在还没试过 open 之前就反问用户「你要打开哪个软件」「是 XX 吗」「要不要帮你打开 XX」——先做再说，只有全部尝试都失败（或真的没有候选）时才在 done 里说明并让用户确认**。仍严禁因为看到「练习/答题/学习」就擅自打开学习通或其他用户没提的 App；用户给了题目截图时优先直接看图作答 done。\n'
        '- 例子：\n'
        '  tap @n12 ttl=900 at=${snap.seq} hash="${snap.hash}" expect="搜索页"\n'
        '  type "猫咪" ttl=900 then=ENTER\n'
        '  swipe (540,1600) -> (540,600) dur=260 ttl=900\n'
        '  press @n24 dur=600 ttl=900\n'
        '  key BACK ttl=900\n'
        '  scroll @n30 dir=up step=300\n'
        '  shot\n'
        '  tap (540,900)\n'
        '  wait 300 ; ask "是否继续？" ; done "已完成"\n'
        '- 多个动作可以用 ; 连成一批（每批 ≤10 条；前一条失败，后面的不执行）。\n'
        '【重要约束】\n'
        '- @nX 只对对应快照有效，请带上 at=${snap.seq} hash="${snap.hash}"；页面已变化会返回 E09，请按最新快照重新决策。\n'
        '- 优先用 @nX 或 #resource-id；"文本" 匹配到多个会返回 E02，此时改用 @nX。\n'
        '- 每次点击/输入后系统会给出回执和新快照；不要重复已经成功的动作。\n'
        '- 支付/转账/密码/验证码等高风险操作必须经用户确认，可能返回 cancelled(E11)。\n'
        '${store.memoryPromptBlock()}'
        '${store.skillsPromptBlock(dslMode: true)}'
        '【当前屏幕快照】\n'
        '${snap.promptText()}';
  }

  Future<bool> _confirmDslAction(
      DslAction action, SafetyDecision safety) async {
    if (safety.level != 'L3' && _turnAllowedKeys.contains(action.verb)) {
      return true;
    }
    final desc = action.verb == 'call'
        ? '${action.toolName ?? action.text ?? ''} ${action.toolArgs ?? ''}'
        : (action.selector?.display ?? action.text ?? action.keyName ?? '');
    final shortDesc = desc.trim().length > 28
        ? '${desc.trim().substring(0, 28)}…'
        : desc.trim();
    _syncTaskProgress(
        '等待确认：${action.verb}${shortDesc.isEmpty ? '' : ' $shortDesc'}',
        force: true);
    final choice = await _confirmUnified(
      title: '需要你确认（${safety.level}）',
      lines: [
        '动作：${action.verb} $desc',
        '风险：${safety.reason}',
      ],
      notifyBody: '${action.verb} $desc · ${safety.reason}',
      safetyLevel: safety.level,
      allowTurn: safety.level != 'L3',
      allowAlways: false,
    );
    if (choice == 'turn' && safety.level != 'L3') {
      _turnAllowedKeys.add(action.verb);
      return true;
    }
    return choice == 'allow';
  }

  Future<bool> _askDslQuestion(String question, int ttlMs) async {
    if (!mounted) return false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('助手提问'),
        content: Text(question),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('好')),
        ],
      ),
    );
    return ok == true;
  }

  /// Skydive DSL v2 模式主循环：
  /// 抓快照 → 请求模型（只输出 DSL） → 解析 → 提交执行（TTL/页面绑定/安全/回执）→ 回执喂回模型
  Future<void> _runDslAgent(ModelChannel channel) async {
    setState(() {
      _busy = true;
      _cancel = false;
      _paused = false;
      _steerInterrupt = false;
      _stopSource = '';
      _turnAllowedKeys.clear();
    });
    await _startTaskControls('DSL 模式：准备屏幕感知…');
    final exec = _buildDslExecutor();
    const maxRounds = 200;
    var parseFails = 0;
    await _refreshForegroundAppCache();

    try {
      for (var round = 0;; round++) {
        if (_cancel) break;
        _steerInterrupt = false;
        _syncTaskProgress('第 ${round + 1} 轮：读取屏幕与模型决策…');
        if (!store.unlimitedToolRounds && round >= maxRounds) {
          session.messages.add(ChatMessage(
            id: newId(),
            role: 'assistant',
            content:
                '已达到单次任务 $maxRounds 轮上限，先停在这里。回复「继续」我会接着做；也可以在 设置 → 工具权限 里打开「不限制工具调用轮数」取消上限。',
          ));
          store.touch(session);
          setState(() {});
          _scrollToEnd();
          break;
        }

        // 1) 感知：抓当前屏幕快照（seq+1，旧 @nX 引用随之失效）
        final snap = await exec.refreshSnapshot();
        if (_cancel) break;
        if (snap == null) {
          session.messages.add(ChatMessage(
            id: newId(),
            role: 'assistant',
            content:
                '⚠️ 读取屏幕失败：连续重试仍拿不到屏幕快照。请确认无障碍「屏幕操作」已开启（设置 → 屏幕操作）；也可能是系统刚好在重绑无障碍服务，等几秒后重新发送即可。',
          ));
          store.touch(session);
          setState(() {});
          _scrollToEnd();
          break;
        }

        _lastDslSnapshotPkg = snap.pkg;
        if (round % 3 == 0) _refreshForegroundAppCache();

        // 2) 请求模型：不带 tools，只让它输出 DSL
        final assistant =
            ChatMessage(id: newId(), role: 'assistant', streaming: true);
        session.messages.add(assistant);
        store.touch(session);
        setState(() {});
        _scrollToEnd();

        // 截图回传：模型能看图就把最近一张截图附在请求里；已知不能看图的模型只给文字回执
        final canSeeImages = store.modelSeesImages(channel.model);
        var sentShots = false;
        if (canSeeImages) {
          for (final m in session.messages.reversed) {
            if (m.role == 'user') {
              sentShots = m.images.isNotEmpty;
              break;
            }
          }
        }
        // 纯文本模型：把用户附带的最新截图/图片做本机 OCR，作为文字塞进系统提示
        // （即使那条附图消息已滑出最近 20 条消息窗口，模型也能持续看到题目/画面文字，而不是只会说「看不到截图」）
        var attachOcr = '';
        if (!canSeeImages) {
          for (final m in session.messages.reversed) {
            if (m.role == 'user' &&
                m.images.isNotEmpty &&
                !m.content.startsWith('〔')) {
              final blocks = <String>[];
              for (final p in m.images) {
                blocks.add(await _ocrReceiptFor(p));
              }
              attachOcr =
                  '【用户附带了截图/图片；当前模型不能直接看图，下面是系统用本机 OCR 识别出的图片文字，请据此理解图片内容】\n${blocks.join('\n')}\n\n';
              break;
            }
          }
        }
        final apiMessages = await _buildApiMessages(
          system: _dslSystemPrompt(snap, attachmentOcr: attachOcr),
          includeImages: canSeeImages,
          keepLastImageMsgs: 1,
          dslKeepRecentMsgs: 20,
        );
        var acc = '';
        var accReason = '';
        var fatalDslApiError = false;
        var retryDslRoundNoImage = false;
        for (var apiTry = 0;; apiTry++) {
          try {
            await for (final d in ApiClient.chatStream(
              channel: channel,
              model: channel.model,
              messages: apiMessages,
              reasoningEffort: store.thinkingEffort,
            )) {
              if (_cancel || _steerInterrupt) break;
              if (d.reasoning.isNotEmpty) {
                accReason += d.reasoning;
                assistant.reasoning = accReason;
                setState(() {});
                _scrollToEnd();
              }
              if (d.text.isNotEmpty) {
                acc += d.text;
                assistant.content = acc;
                setState(() {});
                _scrollToEnd();
              }
              if ((d.text.isNotEmpty || d.reasoning.isNotEmpty) &&
                  store.floatingOverlayEnabled) {
                final src = acc.isNotEmpty ? acc : accReason;
                final tail =
                    src.length > 260 ? src.substring(src.length - 260) : src;
                _syncTaskProgress(
                  acc.isNotEmpty ? '正在决策下一步（DSL）…' : '正在思考…',
                  detail: tail,
                );
              }
            }
            break;
          } catch (e) {
            // 有些模型（如 DeepSeek 文本模型）不接受 image_url：返回 400/422。
            // 记住这个模型不能看图，去掉截图后重试这一轮，别让任务直接断掉。
            if (sentShots &&
                e is ApiException &&
                (e.statusCode == 400 || e.statusCode == 422)) {
              store.markModelNoVision(channel.model);
              assistant.streaming = false;
              assistant.content =
                  '（模型「${channel.model}」不接受图片输入，已自动改用本机 OCR 文字回执重试；截图仍保存在本地）';
              store.touch(session);
              setState(() {});
              _scrollToEnd();
              retryDslRoundNoImage = true;
              break;
            }
            // 超时 / 网络断连 / 限流 429 / 服务端 5xx：自动退避重试最多 3 次，不再一次报错直接终止任务
            if (!_cancel &&
                !_steerInterrupt &&
                isRetryableApiError(e) &&
                apiTry < 3) {
              final delay = apiRetryDelay(apiTry + 1);
              assistant.streaming = false;
              assistant.content =
                  '🔄 网络波动，正在自动重试（第 ${apiTry + 1}/3 次，等待 ${delay.inSeconds} 秒）：${describeError(e)}';
              store.touch(session);
              setState(() {});
              _syncTaskProgress('网络波动，自动重试中（${apiTry + 1}/3）…', force: true);
              _scrollToEnd();
              final endAt = DateTime.now().add(delay);
              while (DateTime.now().isBefore(endAt) &&
                  !_cancel &&
                  !_steerInterrupt) {
                await Future<void>.delayed(const Duration(milliseconds: 200));
              }
              if (_cancel || _steerInterrupt) {
                assistant.streaming = false;
                assistant.content = '（已停止生成）';
                store.touch(session);
                setState(() {});
                break;
              }
              acc = '';
              accReason = '';
              assistant.reasoning = '';
              assistant.content = '';
              assistant.streaming = true;
              store.touch(session);
              setState(() {});
              continue;
            }
            assistant.streaming = false;
            assistant.content = acc.isEmpty
                ? '⚠️ 请求失败：${describeError(e)}'
                : '$acc\n\n⚠️ 请求中断：${describeError(e)}';
            store.touch(session);
            setState(() {});
            fatalDslApiError = true;
            break;
          }
        }
        if (retryDslRoundNoImage) continue;
        if (fatalDslApiError) break;
        assistant.streaming = false;
        if (_cancel) {
          if (acc.isEmpty) assistant.content = '（已停止生成）';
          store.touch(session);
          setState(() {});
          break;
        }
        if (_steerInterrupt) {
          _steerInterrupt = false;
          if (acc.trim().isEmpty) {
            session.messages.remove(assistant);
          } else {
            assistant.content = acc;
          }
          store.touch(session);
          setState(() {});
          continue;
        }
        store.touch(session);
        setState(() {});

        try {
          // 3) 解析模型输出的 DSL 批次（DSML 自动转 DSL + 自动剥离前后中文说明）
          var dsl = _stripDslFence(acc);
          final dsmlScript = (acc.contains('DSML') && acc.contains('invoke'))
              ? _tryConvertDsml(dsl)
              : null;
          dsl = dsmlScript ?? dsl;
          if (dsmlScript != null) {
            // 把野生 <｜｜calls> 标签清洗为干净 DSL：界面不露原始标签，模型下一轮也看着标准格式继续输出
            acc = dsmlScript;
            assistant.content = dsmlScript;
            store.touch(session);
            setState(() {});
          }
          final parsedRes = _parseDslSmart(dsl);
          final DslBatch batch =
              parsedRes.batch ?? DslBatch(dsl, const <DslAction>[]);
          final String? parseErr = parsedRes.err ??
              (batch.actions.isEmpty
                  ? '没有解析到任何可执行动作（禁止输出标签或空内容，必须以 tap / shot / ddz / open / key / wait / done 等动词开头）'
                  : null);
          final int? parsePos = parsedRes.pos;
          if (parseErr != null) {
            parseFails++;
            session.messages.add(ChatMessage(
              id: newId(),
              role: 'user',
              content: '〔Skydive 回执〕E01 解析失败：$parseErr'
                  '${parsePos != null ? '（位置 $parsePos）' : ''}。'
                  '请只输出一条合法的 DSL 批次，不要解释、不要代码块。当前快照 seq=${snap.seq} hash="${snap.hash}"。',
            ));
            store.touch(session);
            setState(() {});
            _scrollToEnd();
            // 开启「不限制工具轮数」时不因解析失败强行中断（E01 回执会喂回模型让它自我纠正）；
            // 未开启时最多连续容错 12 次再停。
            if (!store.unlimitedToolRounds && parseFails >= 12) {
              session.messages.add(ChatMessage(
                id: newId(),
                role: 'assistant',
                content:
                    '模型连续 12 次没有输出合法的 Skydive DSL，先停下来。可以检查「设置 → Skydive DSL 模式」是否开着，或把问题说得更具体些。',
              ));
              store.touch(session);
              setState(() {});
              _scrollToEnd();
              break;
            }
            continue;
          }
          parseFails = 0;

          // 不再强制 openApp 把屏幕切回 lastTargetPkg：用户手动切回Lumo/其他 App 时不能被拽走。
          // 自身页面误触与自杀由 _guardDslAction + 原生 blockedSelfStop 保护。

          // 4) 提交执行（TTL / 页面绑定 / 安全 / 限速 / 回执 全部在本机完成）
          // 加超时和兜底 try/catch：某一批在原生层抛异常或回调卡死时，不再让整个智能体循环悄悄死掉，
          // 而是回一条错误回执喂回模型，让它重新 shot 感知后继续。
          DslBatchResult res;
          try {
            // 不再用 25s 硬 timeout 放弃 Future（否则底层仍在点屏、下一轮又去点互相抢屏）；
            // 改为依靠执行器内的 TTL 预算与 shouldStop 协作停止，插话/手动停止同样立刻生效。
            res = await exec.submit(batch,
                id: 'r${DateTime.now().millisecondsSinceEpoch}_$round');
          } catch (e) {
            res = DslBatchResult(
              id: 'err_${DateTime.now().millisecondsSinceEpoch}',
              acks: const [],
              finished: false,
              errorMessage: '$e',
            );
          }

          // 5) 把回执喂回模型，下一轮它会拿到新快照和回执
          // shot 的截图作为图片附在这条回执上：看得懂图的模型下一轮直接看到画面；
          // 文本模型只拿到路径/尺寸（并会注明看不到图）。
          final shotPaths = <String>[];
          final shotDetails = <Map<String, dynamic>>[];
          for (final a in res.acks) {
            final p = a.detail['shot'];
            if (p is String && p.isNotEmpty) {
              shotPaths.add(p);
              shotDetails.add(a.detail);
            }
          }
          var receiptText = '〔Skydive 回执〕${res.receipt}';
          if (res.errorMessage != null) {
            receiptText =
                '〔Skydive 回执〕本批次执行中断或超时（部分动作可能已执行）：${res.errorMessage}。请先单独发一次 shot 看当前屏幕，再决定下一步，不要盲目重复上一批点击。';
          } else if (shotPaths.isNotEmpty) {
            final sees = store.modelSeesImages(channel.model);
            // 裁剪截图时把坐标换算关系说清楚：屏幕坐标 = 图上坐标 + (x,y)
            final d = shotDetails.last;
            final ox = (d['x'] is num) ? (d['x'] as num).toInt() : 0;
            final oy = (d['y'] is num) ? (d['y'] as num).toInt() : 0;
            final reused = d['reused'] == true;
            final geo = (ox != 0 || oy != 0)
                ? '裁剪图 ${d['w']}×${d['h']}，图左上角在屏幕 ($ox,$oy)：屏幕坐标 = 图上坐标 + ($ox,$oy)'
                : '全屏图 ${d['w']}×${d['h']}，图上像素与屏幕坐标 1:1';
            if (sees) {
              receiptText += '\n（已附上本次截图${reused ? '（复用，屏幕未变化）' : ''}：$geo）';
            } else {
              // 纯文本模型看不到图：改附本机 OCR 文字（每行带屏幕坐标，可直接 tap (x,y)），
              // 而不是只丢一句「你看不到截图」让模型放弃。
              final ocr = await _ocrReceiptFor(shotPaths.last, ox: ox, oy: oy);
              receiptText +=
                  '\n（当前模型「${channel.model}」不能直接看图；截图${reused ? '（复用，屏幕未变化）' : ''}：$geo。以下为本机 OCR 文字回执）\n$ocr';
            }
          }
          if (res.finished) {
            // done 收尾：最终答复由上面的 assistant 消息（界面解包 done 引号文本）直接呈现，
            // 不再把复述答案的 done 回执 JSON 追加进对话，避免末尾刷屏机器回执；下一轮新任务会重新带屏幕快照。
            store.touch(session);
            setState(() {});
            _scrollToEnd();
            break;
          }
          session.messages.add(ChatMessage(
            id: newId(),
            role: 'user',
            content: receiptText,
            images: shotPaths,
          ));
          store.touch(session);
          setState(() {});
          _scrollToEnd();

          if (res.finished) break; // 模型用 done 收尾了
        } catch (e) {
          // 单轮内部兜底：绝不让某一轮异常静默杀掉整个任务，喂回回执让模型重新 shot 继续
          if (_cancel) break;
          parseFails++;
          session.messages.add(ChatMessage(
            id: newId(),
            role: 'user',
            content:
                '〔Skydive 回执〕本轮本机处理出现异常（$e）。请忽略此异常，立刻单独发一次 shot 看当前屏幕，再继续完成原任务。',
          ));
          store.touch(session);
          setState(() {});
          _scrollToEnd();
          if (!store.unlimitedToolRounds && parseFails >= 12) break;
          continue;
        }
      }
    } on Object catch (e) {
      // 总闸兜底：任何未预期异常都以可见消息留下痕迹，绝不无声退出
      session.messages.add(ChatMessage(
        id: newId(),
        role: 'assistant',
        content: '⚠️ 任务因本机内部异常暂停（已保护现场）：$e。回复「继续」我会接着当前屏幕完成。',
      ));
      store.touch(session);
      setState(() {});
      _scrollToEnd();
    } finally {
      await _finishTaskRun();
      _notifyRunFinished();
    }
  }

  // ---------- 模型 / 会话 ----------

  Future<void> _openModelSheet() async {
    if (store.channels.isEmpty) {
      _snack('请先在设置里添加模型渠道');
      Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => SettingsPage(store: store),
      ));
      return;
    }
    final picked = await showModalBottomSheet<ModelChannel>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => _ModelSheet(store: store),
    );
    if (picked != null) {
      store.selectChannel(picked.id);
      _snack('已切换到 ${picked.name}');
    }
  }

  void _newChat() {
    store.createSession();
    setState(() {});
    _scaffoldKey.currentState?.closeDrawer();
  }

  // ---------- UI ----------

  String get _greeting {
    final h = DateTime.now().hour;
    if (h < 6) return '夜深了';
    if (h < 12) return '早上好';
    if (h < 18) return '下午好';
    return '晚上好';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final channel = store.currentChannel;
    return AppBackground(
      child: Scaffold(
        key: _scaffoldKey,
        backgroundColor: Colors.transparent,
        drawer: SessionDrawer(
          store: store,
          onNewChat: _newChat,
          onOpenMemory: () {
            Navigator.of(context).pop();
            Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => MemoryPage(store: store),
            ));
          },
          onOpenSettings: () {
            Navigator.of(context).pop();
            Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => SettingsPage(store: store),
            ));
          },
          onOpenSkills: () {
            Navigator.of(context).pop();
            Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => SkillsPage(store: store),
            ));
          },
          onOpenWorkshop: () {
            Navigator.of(context).pop();
            Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => PocketWorkshopPage(store: store),
            ));
          },
          onOpenHorizon: () {
            Navigator.of(context).pop();
            Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => HorizonPage(
                store: store,
                currentSession: session,
                onOpenSession: (sourceSession) {
                  Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => ChatPage(
                      store: store,
                      session: sourceSession,
                    ),
                  ));
                },
              ),
            ));
          },
          onOpenWorkBuddy: () {
            Navigator.of(context).pop();
            Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => WorkBuddyPage(store: store),
            ));
          },
        ),
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.menu_rounded),
            onPressed: () => _scaffoldKey.currentState?.openDrawer(),
          ),
          titleSpacing: 0,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                session.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 2),
              Row(
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: channel == null
                          ? scheme.error
                          : const Color(0xFF2E9E6B),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      channel == null ? '未配置渠道' : channel.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: scheme.onSurfaceVariant,
                        fontWeight: FontWeight.w400,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
          actions: [
            _modelChip(),
            if (MediaQuery.sizeOf(context).width < 920)
              IconButton(
                icon: const Icon(Icons.view_sidebar_outlined, size: 20),
                tooltip: '打开 AI 工作区',
                onPressed: _openAiWorkspace,
              ),
            IconButton(
              icon: const Icon(Icons.history_rounded, size: 20),
              tooltip: '任务版本 / 检查点',
              onPressed: _openCheckpoints,
            ),
            IconButton(
              icon: const Icon(Icons.edit_square, size: 20),
              tooltip: '新建对话',
              onPressed: _newChat,
            ),
            const SizedBox(width: 4),
          ],
        ),
        body: LayoutBuilder(
          builder: (context, constraints) {
            final mainWorkspace = Column(
              children: [
                if (constraints.maxWidth >= 920)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        '主工作区 · 对话与输入',
                        style: Theme.of(context).textTheme.labelMedium,
                      ),
                    ),
                  ),
                // 对话进行中也能随时改「这次对话的预设 / 权限」（首页空状态里还有 Agent 选择 chip）
                if (session.messages.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 0, 10, 0),
                    child: Row(
                      children: [
                        _homeChip(
                          icon:
                              presetIcons[session.preset] ?? Icons.tune_rounded,
                          label: presetTitle(session.preset),
                          onTap: () async {
                            final changed = await showConversationPresetSheet(
                                context, store, session);
                            if (changed && mounted) setState(() {});
                          },
                        ),
                        _homeChip(
                          icon: permIcons[
                                  store.effectivePermissionMode(session)] ??
                              Icons.shield_outlined,
                          label:
                              permTitle(store.effectivePermissionMode(session)),
                          onTap: () async {
                            final changed =
                                await showConversationPermissionSheet(
                                    context, store, session);
                            if (changed && mounted) setState(() {});
                          },
                        ),
                      ],
                    ),
                  ),
                Expanded(
                  child:
                      session.messages.isEmpty ? _emptyState() : _messageList(),
                ),
                SafeArea(
                  top: false,
                  child: Composer(
                    controller: _input,
                    focusNode: _focus,
                    images: _images,
                    busy: _busy,
                    thinkingEffort: store.thinkingEffort,
                    thinkingExpanded: _thinkingOpen,
                    onToggleThinking: () =>
                        setState(() => _thinkingOpen = !_thinkingOpen),
                    onSelectThinking: (v) {
                      store.setThinkingEffort(v);
                      setState(() => _thinkingOpen = false);
                    },
                    onPickImage: _pickImages,
                    onRemoveImage: (p) => setState(() => _images.remove(p)),
                    onSend: _send,
                    onVoiceInput: _voiceInput,
                    voiceInputBusy: _voiceInputBusy,
                    optimizingPrompt: _optimizingPrompt,
                    onOptimizePrompt: _optimizePrompt,
                    paused: _paused,
                    onTogglePause: _togglePauseLocal,
                    onOpenSkills: _openSkillsPage,
                    onStop: (src) {
                      _requestStop(src);
                      _snack('已请求停止当前任务');
                    },
                  ),
                ),
              ],
            );
            if (constraints.maxWidth < 920) return mainWorkspace;
            return Row(
              children: [
                Expanded(child: mainWorkspace),
                Container(width: 1, color: scheme.outlineVariant),
                SizedBox(width: 320, child: _buildAiWorkspacePanel()),
              ],
            );
          },
        ),
      ),
    );
  }

  AiWorkspacePanel _buildAiWorkspacePanel() => AiWorkspacePanel(
        onCounterfactual: () => Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => CounterfactualPage(
            store: store,
            session: session,
            onUseDraft: _useCounterfactualDraft,
          ),
        )),
        onDream: () => Navigator.of(context).push(MaterialPageRoute(
          builder: (_) =>
              DreamPage(store: store, session: session, busy: () => _busy),
        )),
        onAtlas: () => Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => AtlasPage(store: store, session: session),
        )),
        onCompare: () => Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => ComparisonPage(channels: store.channels),
        )),
        onP2Capabilities: () => Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => P2CapabilitiesPage(store: store),
        )),
        modelLabel: store.currentChannel?.name ?? '未配置渠道',
        permissionLabel: permTitle(store.effectivePermissionMode(session)),
        taskRunning: _busy,
        taskPaused: _paused,
        taskProgress: _lastTaskProgress,
        taskMiniWindowEnabled: store.taskMiniWindowEnabled,
        systemIslandEnabled: store.floatingOverlayEnabled,
        onTogglePause: _busy ? _togglePauseLocal : null,
        onStop: _busy
            ? () {
                _requestStop('AI工作区');
                _snack('已请求停止当前任务');
              }
            : null,
      );

  void _useCounterfactualDraft(String text) {
    _input.value = TextEditingValue(
        text: text, selection: TextSelection.collapsed(offset: text.length));
    Navigator.of(context).pop();
    _snack('方案已放入聊天草稿。发送时会重新检查页面和权限。');
  }

  Future<void> _openAiWorkspace() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) => SizedBox(
        height: MediaQuery.sizeOf(sheetContext).height * 0.78,
        child: _buildAiWorkspacePanel(),
      ),
    );
  }

  Future<void> _openCheckpoints() async {
    if (_busy) {
      _snack('任务运行中，请先暂停或停止，再创建检查点。');
      return;
    }
    final restored = await Navigator.of(context).push<ChatSession>(
      MaterialPageRoute(
        builder: (_) => CheckpointsPage(store: store, session: session),
      ),
    );
    if (!mounted || restored == null) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => ChatPage(store: store, session: restored),
    ));
  }

  Widget _modelChip() {
    final scheme = Theme.of(context).colorScheme;
    final channel = store.currentChannel;
    if (MediaQuery.sizeOf(context).width < 440) {
      return IconButton(
        tooltip: channel == null ? '选择模型' : '选择模型 · ${channel.model}',
        onPressed: _openModelSheet,
        icon: const Icon(Icons.hub_outlined, size: 20),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(right: 2),
      child: InkWell(
        onTap: _openModelSheet,
        borderRadius: BorderRadius.circular(20),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: scheme.primary.withValues(alpha: 0.09),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.auto_awesome, size: 13, color: scheme.primary),
              const SizedBox(width: 4),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 128),
                child: Text(
                  channel?.model ?? '选择模型',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: scheme.primary,
                  ),
                ),
              ),
              Icon(Icons.expand_more, size: 15, color: scheme.primary),
            ],
          ),
        ),
      ),
    );
  }

  /// 首页下拉 chip（Agent / 预设 / 权限）：「图标 文案 ⌄」
  Widget _homeChip({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: scheme.onSurfaceVariant),
            const SizedBox(width: 5),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 140),
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            Icon(Icons.expand_more_rounded,
                size: 16, color: scheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }

  Widget _emptyState() {
    final scheme = Theme.of(context).colorScheme;
    final quick = <(IconData, String)>[
      (Icons.edit_note_rounded, '帮我把这段话润色成小红书文案：'),
      (Icons.calculate_outlined, '算一下 (128*3-40)/2 等于多少'),
      (Icons.schedule, '现在几点了？顺便告诉我今天星期几'),
      (Icons.code, '写个 Python 脚本统计某个文件夹里各类型文件的大小'),
    ];
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 12),
      children: [
        const SizedBox(height: 30),
        Center(
          child: Container(
            width: 62,
            height: 62,
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFF2B2B2B), Color(0xFF000000)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(21),
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFF000000).withValues(alpha: 0.3),
                  blurRadius: 22,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child:
                const Icon(Icons.auto_awesome, color: Colors.white, size: 28),
          ),
        ),
        const SizedBox(height: 18),
        Center(
          child: Text(
            _greeting,
            style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700),
          ),
        ),
        const SizedBox(height: 6),
        Center(
          child: Text(
            '今天想做点什么？',
            style: TextStyle(
              fontSize: 14,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.85),
            ),
          ),
        ),
        const SizedBox(height: 10),
        // 对话首页三个下拉 chip：选择 Agent（模型渠道） / 这次对话的预设 / 这次对话的权限
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 6,
          runSpacing: 2,
          children: [
            _homeChip(
              icon: Icons.smart_toy_outlined,
              label: store.currentChannel == null
                  ? '选择 Agent'
                  : (store.currentChannel!.name.isNotEmpty
                      ? store.currentChannel!.name
                      : store.currentChannel!.model),
              onTap: () async {
                final changed = await showAgentSheet(context, store);
                if (changed && mounted) setState(() {});
              },
            ),
            _homeChip(
              icon: presetIcons[session.preset] ?? Icons.tune_rounded,
              label: presetTitle(session.preset),
              onTap: () async {
                final changed =
                    await showConversationPresetSheet(context, store, session);
                if (changed && mounted) {
                  setState(() {});
                  _snack('本次对话预设：${presetTitle(session.preset)}'
                      '${presetUsesTools(session.preset) ? '' : '（不调用工具）'}');
                }
              },
            ),
            _homeChip(
              icon: permIcons[store.effectivePermissionMode(session)] ??
                  Icons.shield_outlined,
              label: permTitle(store.effectivePermissionMode(session)),
              onTap: () async {
                final changed = await showConversationPermissionSheet(
                    context, store, session);
                if (changed && mounted) {
                  setState(() {});
                  _snack(
                      '本次对话权限：${permTitle(store.effectivePermissionMode(session))}');
                }
              },
            ),
          ],
        ),
        const SizedBox(height: 22),
        for (final (icon, text) in quick)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _QuickAction(
              icon: icon,
              text: text,
              onTap: () {
                // 以冒号结尾的是「半句指令」，填入输入框等用户补充；
                // 其余完整问题直接发送，少点一次发送按钮。
                if (text.endsWith('：') || text.endsWith(':')) {
                  _input.text = text;
                  _input.selection =
                      TextSelection.collapsed(offset: text.length);
                  _focus.requestFocus();
                } else {
                  _sendText(text, const <String>[]);
                }
              },
            ),
          ),
        if (store.channels.isEmpty) ...[
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.07),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: scheme.primary.withValues(alpha: 0.18)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('第一次使用，先配一个模型渠道',
                    style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                        color: scheme.primary)),
                const SizedBox(height: 6),
                Text(
                  '填 Base URL（到 /v1 为止）、API Key 和模型名，例如 DeepSeek、通义、Kimi 等任意 OpenAI 兼容服务。',
                  style: TextStyle(
                      fontSize: 12.5,
                      height: 1.5,
                      color: scheme.onSurfaceVariant),
                ),
                const SizedBox(height: 12),
                FilledButton.tonal(
                  onPressed: () {
                    Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => SettingsPage(store: store),
                    ));
                  },
                  child: const Text('去设置'),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _messageList() {
    final rows = chatDisplayRows(session.messages, _expandedHistory);
    return ListView.builder(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      itemCount: rows.length,
      itemBuilder: (context, i) {
        final row = rows[i];
        final m = row.first;
        if (row.isHistory) {
          return _AssistantHistoryButton(
            key: ObjectKey(row.first),
            row: row,
            onPressed: () => setState(() {
              if (row.expanded) {
                _expandedHistory.remove(m);
              } else {
                _expandedHistory.add(m);
              }
            }),
          );
        }
        // Skydive 回执只作为紧凑折叠卡展示（session.messages 原文不动，模型上下文不受影响）
        if (isAssistantReceipt(m) && m.content.startsWith('〔Skydive 回执〕')) {
          return Padding(
            key: ValueKey<ChatMessage>(m),
            padding: const EdgeInsets.only(bottom: 8),
            child: _SkydiveReceiptCard(
              content: m.content,
              onCopy: () {
                Clipboard.setData(ClipboardData(text: m.content));
                _snack('已复制回执');
              },
            ),
          );
        }
        final doneText = (!m.streaming && m.role == 'assistant')
            ? skydiveDoneAnswerText(m.content)
            : null;
        final displayMsg = doneText != null
            ? ChatMessage(
                id: m.id,
                role: m.role,
                content: doneText,
                reasoning: m.reasoning,
                images: m.images,
                time: m.time,
              )
            : m;
        return GestureDetector(
          key: ValueKey<ChatMessage>(m),
          onTap: () {
            if (displayMsg.content.trim().isEmpty) return;
            if (m.role == 'user') {
              showModalBottomSheet<void>(
                context: context,
                backgroundColor: Colors.transparent,
                builder: (ctx) => _MessageActions(
                  text: m.content,
                  onEdit: () {
                    Navigator.of(ctx).pop();
                    _input.text = m.content;
                    _input.selection =
                        TextSelection.collapsed(offset: _input.text.length);
                    _focus.requestFocus();
                  },
                ),
              );
            }
          },
          child: MessageItem(
            message: displayMsg,
            inHistory: row.detail,
            onLongPress: () {
              Clipboard.setData(ClipboardData(text: displayMsg.content));
              _snack('已复制');
            },
          ),
        );
      },
    );
  }
}

class _AssistantHistoryButton extends StatelessWidget {
  final ChatDisplayRow row;
  final VoidCallback onPressed;

  const _AssistantHistoryButton({
    super.key,
    required this.row,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final label =
        row.actions == 0 ? '过程记录 · ${row.count} 条' : '操作过程 · ${row.actions} 次';
    return Padding(
      padding: const EdgeInsets.only(right: 24, top: 4, bottom: 6),
      child: Semantics(
        button: true,
        expanded: row.expanded,
        child: Material(
          color: colors.surfaceContainerLow,
          shape: RoundedRectangleBorder(
            side:
                BorderSide(color: colors.outlineVariant.withValues(alpha: .55)),
            borderRadius: BorderRadius.circular(16),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                child: Row(
                  children: [
                    Icon(Icons.format_list_bulleted_rounded,
                        size: 18, color: colors.primary),
                    const SizedBox(width: 10),
                    Expanded(
                        child: Text(label,
                            style: Theme.of(context).textTheme.labelLarge)),
                    const SizedBox(width: 6),
                    Text(row.expanded ? '收起' : '查看',
                        style: Theme.of(context)
                            .textTheme
                            .labelMedium
                            ?.copyWith(color: colors.onSurfaceVariant)),
                    Icon(row.expanded ? Icons.expand_less : Icons.expand_more,
                        size: 18, color: colors.onSurfaceVariant),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Skydive 回执紧凑折叠卡：默认只显示一行摘要（工具名/状态码/耗时），点击展开完整 JSON。
class _SkydiveReceiptCard extends StatefulWidget {
  final String content;
  final VoidCallback onCopy;
  const _SkydiveReceiptCard({required this.content, required this.onCopy});

  @override
  State<_SkydiveReceiptCard> createState() => _SkydiveReceiptCardState();
}

class _SkydiveReceiptCardState extends State<_SkydiveReceiptCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final summary = skydiveReceiptSummary(widget.content);
    final isOk = summary.startsWith('任务已完成') ||
        (widget.content.contains('"code":"E00"') ||
            widget.content.contains('"code": "E00"'));
    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints:
            BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.82),
        child: Material(
          color: dark
              ? Colors.white.withValues(alpha: 0.05)
              : Colors.white.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => setState(() => _expanded = !_expanded),
            onLongPress: widget.onCopy,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: scheme.outlineVariant.withValues(alpha: 0.3),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        isOk
                            ? Icons.check_circle_outline_rounded
                            : Icons.error_outline_rounded,
                        size: 15,
                        color: isOk ? scheme.primary : const Color(0xFFE67E22),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          summary,
                          maxLines: _expanded ? null : 1,
                          overflow: _expanded
                              ? TextOverflow.visible
                              : TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: scheme.onSurface.withValues(alpha: 0.8),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        _expanded
                            ? Icons.keyboard_arrow_up_rounded
                            : Icons.keyboard_arrow_down_rounded,
                        size: 16,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
                      ),
                    ],
                  ),
                  if (_expanded) ...[
                    const SizedBox(height: 8),
                    SelectableText(
                      widget.content,
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.35,
                        color: scheme.onSurface.withValues(alpha: 0.72),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _QuickAction extends StatelessWidget {
  final IconData icon;
  final String text;
  final VoidCallback onTap;
  const _QuickAction(
      {required this.icon, required this.text, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        decoration: BoxDecoration(
          color: dark
              ? Colors.white.withValues(alpha: 0.04)
              : Colors.white.withValues(alpha: 0.75),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: scheme.outlineVariant.withValues(alpha: 0.35),
          ),
        ),
        child: Row(
          children: [
            Icon(icon, size: 17, color: scheme.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13.5,
                  color: scheme.onSurface.withValues(alpha: 0.85),
                ),
              ),
            ),
            Icon(Icons.north_east_rounded,
                size: 13,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.5)),
          ],
        ),
      ),
    );
  }
}

class _MessageActions extends StatelessWidget {
  final String text;
  final VoidCallback onEdit;
  const _MessageActions({required this.text, required this.onEdit});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      child: Container(
        margin: const EdgeInsets.all(12),
        padding: const EdgeInsets.symmetric(vertical: 8),
        decoration: BoxDecoration(
          color: scheme.surface,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.copy_rounded, size: 20),
              title: const Text('复制'),
              onTap: () {
                Clipboard.setData(ClipboardData(text: text));
                Navigator.of(context).pop();
              },
            ),
            ListTile(
              leading: const Icon(Icons.edit_outlined, size: 20),
              title: const Text('编辑后重发'),
              onTap: onEdit,
            ),
          ],
        ),
      ),
    );
  }
}

class _ModelSheet extends StatefulWidget {
  final AppStore store;
  const _ModelSheet({required this.store});

  @override
  State<_ModelSheet> createState() => _ModelSheetState();
}

class _ModelSheetState extends State<_ModelSheet> {
  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final scheme = Theme.of(context).colorScheme;
    final current = store.channels.where((c) => c.id == store.currentChannelId);
    final curModel = current.isEmpty ? '' : current.first.model;
    return Container(
      margin: const EdgeInsets.all(12),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: scheme.outlineVariant,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Text('选择模型',
              style: Theme.of(context)
                  .textTheme
                  .titleMedium
                  ?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          Text('每个渠道对应一个「主机」，切换即切换请求端点',
              style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant)),
          const SizedBox(height: 12),
          for (final c in store.channels)
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 8),
              leading: Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child:
                    Icon(Icons.dns_outlined, size: 18, color: scheme.primary),
              ),
              title: Text(c.name,
                  style: const TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w600)),
              subtitle: Text(
                '${c.model} · ${c.baseUrl.replaceFirst(RegExp(r'^https?://'), '')}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
              ),
              trailing: c.id == store.currentChannelId
                  ? Icon(Icons.check_circle, color: scheme.primary, size: 20)
                  : null,
              onTap: () => Navigator.of(context).pop(c),
            ),
          // 手动开关：纯文本模型（看不到图片）走本机 OCR 文字回执，不必等接口报 400 才自动记住
          if (curModel.isNotEmpty) ...[
            const SizedBox(height: 6),
            SwitchListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 8),
              secondary: Icon(Icons.image_not_supported_outlined,
                  size: 20, color: scheme.onSurfaceVariant),
              title: const Text('该模型看不到图片（用本机 OCR）',
                  style:
                      TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
              subtitle: Text(
                '纯文本模型：截图/附图先在本机 OCR 成文字和坐标再发给它，不再发送图片',
                style:
                    TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
              ),
              value: !store.modelSeesImages(curModel),
              onChanged: (v) =>
                  setState(() => store.setModelNoVision(curModel, v)),
            ),
          ],
        ],
      ),
    );
  }
}

/// 启动权限弹窗：列出缺失的系统权限（无障碍屏幕操作 / 相册读取），点「去开启」逐个申请。

/// 把一条助手消息转成接口格式（OpenAI 兼容 /chat/completions 的 messages 元素）。
///
/// 思考模式（含「思考强度=自动」，即不传 reasoning_effort 走模型默认思考）下，
/// DeepSeek 要求：发起工具调用的 assistant 消息必须把它当时返回的
/// reasoning_content 一并回传，否则下一轮请求直接 HTTP 400：
///   The `reasoning_content` in the thinking mode must be passed back to the API.
/// 思考关闭时该字段为空串，接口同样接受；旧会话没存思考过程也回传空串兜底。
/// 普通（不带 tool_calls 的）助手消息按文档不需要回传 reasoning_content。
/// 过程噪音消息（报错横幅、停止提示、重试中提示）：界面展示给用户即可，不放进模型上下文。
bool isNonContextNoiseMessage(ChatMessage m) {
  if (m.role != 'assistant') return false;
  final t = m.content.trimLeft();
  return t.startsWith('⚠️ 请求失败：') ||
      t.startsWith('⚠️ 任务因本机内部异常暂停') ||
      t.startsWith('🔄 网络波动，正在自动重试') ||
      t.contains('⏹ 任务已停止（原因：') ||
      t == '（已停止生成）';
}

/// 判断模型回复是否属于「只说不做」（宣称要去操作但没调用工具）的短文本。
bool looksLikeUnfinishedPlan(String raw) {
  final t = raw.trim();
  if (t.isEmpty || t.length > 180) return false;
  const actionWords = [
    '打开',
    '点击',
    '查看',
    '进入',
    '完成',
    '执行',
    '检查',
    '操作',
    '截屏',
    '看看',
    '搜索',
    '练习'
  ];
  const intentWords = [
    '我现在',
    '我先',
    '接下来我',
    '我将',
    '让我',
    '下面我',
    '我准备',
    '现在为你',
    '正在为你',
    '稍等',
    '马上为你',
    '首先我',
    '第一步'
  ];
  final hasIntent = intentWords.any(t.contains);
  final hasAction = actionWords.any(t.contains);
  if (hasIntent && hasAction) return true;
  if (t.length < 80 && (t.endsWith('：') || t.endsWith(':'))) return true;
  return false;
}

Map<String, dynamic> buildAssistantApiMessage(ChatMessage m) {
  final map = <String, dynamic>{
    'role': 'assistant',
    'content': m.content,
  };
  if (m.toolCall != null) {
    map['tool_calls'] = [
      {
        'id': m.toolCall!.id,
        'type': 'function',
        'function': {
          'name': m.toolCall!.name,
          'arguments': m.toolCall!.arguments,
        },
      }
    ];
    map['reasoning_content'] = m.reasoning;
  }
  return map;
}

/// 统一安全确认对话框：与通知栏「允许 / 拒绝」按钮共享同一个 [signal]，
/// 任一端先操作即刻同步关闭；倒计时结束未选择自动按「拒绝」收尾。
class _ConfirmDialog extends StatefulWidget {
  final String title;
  final List<String> lines;
  final String safetyLevel;
  final bool allowTurn;
  final bool allowAlways;
  final ValueNotifier<String?> signal;
  final int timeoutSeconds;

  const _ConfirmDialog({
    required this.title,
    required this.lines,
    required this.safetyLevel,
    required this.allowTurn,
    required this.allowAlways,
    required this.signal,
    required this.timeoutSeconds,
  });

  @override
  State<_ConfirmDialog> createState() => _ConfirmDialogState();
}

class _ConfirmDialogState extends State<_ConfirmDialog> {
  late int _left = widget.timeoutSeconds;
  Timer? _timer;
  bool _closed = false;

  @override
  void initState() {
    super.initState();
    widget.signal.addListener(_onSignal);
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted || _closed) {
        t.cancel();
        return;
      }
      setState(() => _left--);
      if (_left <= 0) {
        _pick('deny');
      }
    });
  }

  void _onSignal() {
    final v = widget.signal.value;
    if (v != null && !_closed) {
      _closed = true;
      if (mounted) Navigator.of(context).pop(v);
    }
  }

  void _pick(String v) {
    if (_closed) return;
    _closed = true;
    _timer?.cancel();
    if (widget.signal.value == null) widget.signal.value = v;
    if (mounted) Navigator.of(context).pop(v);
  }

  @override
  void dispose() {
    _timer?.cancel();
    widget.signal.removeListener(_onSignal);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isL3 = widget.safetyLevel == 'L3';
    return AlertDialog(
      title: Row(
        children: [
          Icon(isL3 ? Icons.gpp_maybe_rounded : Icons.shield_outlined,
              color: isL3 ? Colors.orange.shade800 : scheme.primary, size: 24),
          const SizedBox(width: 8),
          Expanded(
              child: Text(widget.title, style: const TextStyle(fontSize: 17))),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final line in widget.lines)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: SelectableText(line,
                    style: TextStyle(
                        fontSize: 13.5,
                        height: 1.45,
                        fontWeight: line.startsWith('风险')
                            ? FontWeight.w600
                            : FontWeight.w400)),
              ),
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  Icon(Icons.timer_outlined,
                      size: 16, color: scheme.onSurfaceVariant),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _left > 0 ? '$_left 秒后将自动拒绝' : '正在关闭…',
                      style: TextStyle(
                          fontSize: 12.5,
                          color: scheme.onSurfaceVariant,
                          fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
            if (!widget.allowTurn)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text('L3 高风险操作不支持「本轮同类放行」',
                    style: TextStyle(
                        fontSize: 11.5, color: scheme.onSurfaceVariant)),
              ),
          ],
        ),
      ),
      actions: [
        Wrap(
          spacing: 4,
          runSpacing: 4,
          alignment: WrapAlignment.end,
          children: [
            TextButton(
              onPressed: () => _pick('deny'),
              child:
                  const Text('拒绝', style: TextStyle(color: Color(0xFFE5484D))),
            ),
            if (widget.allowTurn)
              TextButton(
                onPressed: () => _pick('turn'),
                child: const Text('本轮同类允许'),
              ),
            if (widget.allowAlways)
              TextButton(
                onPressed: () => _pick('always'),
                child: const Text('以后自动允许'),
              ),
            FilledButton(
              onPressed: () => _pick('allow'),
              child: const Text('允许一次'),
            ),
          ],
        ),
      ],
    );
  }
}
