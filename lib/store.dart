import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';
import 'permission_policy.dart';
import 'focus_mode_bridge.dart';
import 'phone_control.dart';
import 'skills.dart';
import 'skydive/safety.dart';

String newId() {
  final r = Random();
  return '${DateTime.now().microsecondsSinceEpoch}_${r.nextInt(99999)}';
}

/// 一条长期记忆
class MemoryItem {
  final String id;
  final String text;
  final int createdAt;

  MemoryItem({required this.id, required this.text, required this.createdAt});

  Map<String, dynamic> toJson() => {
        'id': id,
        'text': text,
        'createdAt': createdAt,
      };

  factory MemoryItem.fromJson(Map<String, dynamic> j) => MemoryItem(
        id: (j['id'] ?? '') as String,
        text: (j['text'] ?? '') as String,
        createdAt: (j['createdAt'] as num?)?.toInt() ?? 0,
      );
}

class AppStore extends ChangeNotifier {
  static const _storageKey = 'pocket_agent_state_v1';

  final List<ChatSession> sessions = <ChatSession>[];
  final List<ModelChannel> channels = <ModelChannel>[];
  final Set<String> autoAllowedTools = <String>{};
  String? currentChannelId;
  String? currentSessionId;
  String themeMode = 'system'; // system | light | dark
  double fontScale = 1.0;
  bool watchAutoSync = true;

  /// 专注模式读屏方式：accessibility（无障碍截图，默认）| projection（系统屏幕共享）
  String focusCaptureMode = 'accessibility';

  /// 专注模式运行期间禁用 Lumo 悬浮窗（悬浮光标等），默认开启
  bool focusBlockOverlays = true;

  /// 思考强度：auto（不传，跟随模型默认）| none | low | medium | high
  String thinkingEffort = 'none';

  /// 自动同意所有工具（不再逐个弹确认面板）
  bool autoApproveAllTools = false;

  /// 新对话默认权限档：readonly（仅可查看）| workspace（工作区内修改，默认）| full（完全权限）
  /// full 与 autoApproveAllTools 同步（旧开关兼容）；L3 高危任何档位都强制确认
  String permissionMode = permWorkspace;

  /// 手机操控确认：always_allow（始终免确认）| sensitive（敏感操作先确认，默认）| every（每次都确认）
  String phoneConfirm = phoneConfirmSensitive;

  /// 「访问手机文件」开关（AI 可读写手机存储；对应系统所有文件访问权限）
  bool fileAccessEnabled = false;

  /// 能力引导页（「想让 Lumo 帮你做哪些事」）是否已完成 / 跳过
  bool onboardingDone = false;

  /// 打开 App 时自动检查并索要系统权限（无障碍屏幕操作、相册读取）
  bool askPermissionsOnLaunch = true;

  /// App 在后台时，助手回复完成 / 需要确认工具调用时发通知
  bool notifyOnEvents = true;

  /// 不限制单次任务的工具调用轮数（取消 200 轮上限，任务会一直做到结束；
  /// 想中途停下随时点输入框右侧的「停止生成」）。默认开启。
  bool unlimitedToolRounds = true;

  /// Skydive DSL v2 模式：模型每轮只输出 DSL 动作（tap / swipe / type …），
  /// 由本机 DSL 执行器校验 TTL / 页面绑定 / 安全后执行，不再走 JSON function calling。
  bool skydiveDslMode = false;

  /// 已探测到「不接受图片输入」的模型（按模型 ID 记录）。
  /// DSL 的 shot 截图回传时：这里的模型只拿到文字回执（路径 / 尺寸），
  /// 不再把图片塞进请求，避免每轮都 HTTP 400。
  final Set<String> noVisionModels = <String>{};

  /// 长期记忆（跨对话保留、自动注入普通与 DSL 模式提示词），最新记录在最前
  final List<MemoryItem> memories = <MemoryItem>[];

  /// 是否启用长期记忆（关闭后只不再注入模型，本地已存记忆保留）
  bool memoryEnabled = true;

  /// 可本地回放的技能宏（DSL 模板 + 参数默认值）
  final List<SkillItem> skills = <SkillItem>[];
  bool skillsSeeded = false;

  /// P0 新能力开关（默认开启）
  bool floatingOverlayEnabled = true;
  bool foregroundServiceEnabled = true;
  bool notificationApprovalEnabled = true;
  bool normalToolSafetyEnabled = true;
  bool paymentAppGuard = true;
  String blockedPackagesText = '';

  bool loaded = false;

  SharedPreferences? _prefs;

  // ---------- 持久化 ----------

  Future<void> load() async {
    _prefs = await SharedPreferences.getInstance();
    final raw = _prefs!.getString(_storageKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final j = jsonDecode(raw) as Map<String, dynamic>;
        final s = (j['sessions'] ?? const <dynamic>[]) as List;
        sessions
          ..clear()
          ..addAll(s
              .map((e) => ChatSession.fromJson(Map<String, dynamic>.from(e as Map))));
        final c = (j['channels'] ?? const <dynamic>[]) as List;
        channels.clear();
        var needKeyMigration = false;
        for (final rawCh in c) {
          final m = Map<String, dynamic>.from(rawCh as Map);
          final enc = (m['apiKeyEnc'] ?? '').toString();
          String apiKey;
          if (enc.isNotEmpty) {
            apiKey = await _decryptApiKey(enc);
          } else {
            apiKey = (m['apiKey'] ?? '').toString();
            if (apiKey.isNotEmpty) needKeyMigration = true;
          }
          if (enc.isEmpty && apiKey.isNotEmpty) needKeyMigration = true;
          channels.add(ModelChannel(
            id: (m['id'] ?? '') as String,
            name: (m['name'] ?? '') as String,
            baseUrl: (m['baseUrl'] ?? '') as String,
            apiKey: apiKey,
            model: (m['model'] ?? '') as String,
          ));
        }
        _legacyKeyMigrationPending = needKeyMigration;
        currentChannelId = j['currentChannelId'] as String?;
        currentSessionId = j['currentSessionId'] as String?;
        themeMode = (j['themeMode'] ?? 'system') as String;
        fontScale = (j['fontScale'] as num?)?.toDouble() ?? 1.0;
        watchAutoSync = (j['watchAutoSync'] as bool?) ?? true;
        focusCaptureMode = (j['focusCaptureMode'] == 'projection') ? 'projection' : 'accessibility';
        focusBlockOverlays = (j['focusBlockOverlays'] ?? true) == true;
        thinkingEffort = (j['thinkingEffort'] ?? 'none') as String;
        autoApproveAllTools = (j['autoApproveAll'] ?? false) == true;
        permissionMode = j.containsKey('permissionMode')
            ? normalizePermMode(j['permissionMode'] as String?)
            : (autoApproveAllTools ? permFull : permWorkspace);
        phoneConfirm = normalizePhoneConfirm(j['phoneConfirm'] as String?);
        fileAccessEnabled = (j['fileAccessEnabled'] ?? false) == true;
        onboardingDone = (j['onboardingDone'] ?? false) == true;
        // 兼容：旧数据里 autoApproveAll=true 视为 full 档
        autoApproveAllTools = permissionMode == permFull;
        askPermissionsOnLaunch = (j['askPermissionsOnLaunch'] ?? true) == true;
        notifyOnEvents = (j['notifyOnEvents'] ?? true) == true;
        unlimitedToolRounds = (j['unlimitedToolRounds'] ?? true) == true;
        skydiveDslMode = (j['skydiveDslMode'] ?? false) == true;
        noVisionModels.addAll(
            ((j['noVisionModels'] ?? const <dynamic>[]) as List)
                .map((e) => e.toString()));
        autoAllowedTools.addAll(
            ((j['autoAllowed'] ?? const <dynamic>[]) as List).map((e) => e.toString()));
        memories
          ..clear()
          ..addAll(((j['memories'] ?? const <dynamic>[]) as List).map((e) =>
              MemoryItem.fromJson(Map<String, dynamic>.from(e as Map))));
        memoryEnabled = (j['memoryEnabled'] ?? true) == true;
        skillsSeeded = j['skillsSeeded'] == true;
        skills
          ..clear()
          ..addAll(((j['skills'] ?? const <dynamic>[]) as List).map((e) =>
              SkillItem.fromJson(Map<String, dynamic>.from(e as Map))));
        floatingOverlayEnabled = (j['floatingOverlay'] ?? true) == true;
        foregroundServiceEnabled = (j['foregroundService'] ?? true) == true;
        notificationApprovalEnabled = (j['notifyApproval'] ?? true) == true;
        normalToolSafetyEnabled = (j['normalToolSafety'] ?? true) == true;
        paymentAppGuard = (j['paymentAppGuard'] ?? true) == true;
        blockedPackagesText = (j['blockedPackages'] ?? '').toString();
      } catch (_) {
        // 数据损坏时忽略，从空状态启动
      }
    }
    if (!skillsSeeded && skills.isEmpty) {
      skills.addAll(buildDefaultSkills());
      skillsSeeded = true;
    }
    loaded = true;
    // 把已保存的专注模式偏好同步给原生侧（启动时原生据此选择读屏通道 / 是否禁用悬浮窗）
    FocusModeBridge.setCapturePreference(focusCaptureMode);
    FocusModeBridge.setOverlayBlock(focusBlockOverlays);
    _syncSafetyGlobals();
    if (sessions.isEmpty) {
      sessions.add(ChatSession(id: newId()));
    }
    if (sessionById(currentSessionId ?? '') == null) {
      currentSessionId = sortedSessions.first.id;
    }
    notifyListeners();
    if (_legacyKeyMigrationPending || skills.isNotEmpty) {
      _legacyKeyMigrationPending = false;
      save();
    }
  }

  bool _legacyKeyMigrationPending = false;
  Future<void> _saveChain = Future<void>.value();
  final Map<String, String> _encKeyCache = <String, String>{};

  void _syncSafetyGlobals() {
    SafetyEngine.guardPaymentApps = paymentAppGuard;
    SafetyEngine.extraBlockedPkgs = blockedPackagesText
        .split(RegExp(r'[\s,，、;；]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet();
  }

  Future<String> _encryptApiKey(String plain) async {
    if (plain.isEmpty) return '';
    final cached = _encKeyCache[plain];
    if (cached != null) return cached;
    final enc = await PhoneControl.encryptSecret(plain);
    final out = (enc != null && enc.startsWith('enc1:'))
        ? enc
        : 'plainb64:${base64Encode(utf8.encode(plain))}';
    _encKeyCache[plain] = out;
    return out;
  }

  Future<String> _decryptApiKey(String blob) async {
    if (blob.isEmpty) return '';
    if (blob.startsWith('plainb64:')) {
      try {
        return utf8.decode(base64Decode(blob.substring('plainb64:'.length)));
      } catch (_) {
        return '';
      }
    }
    final dec = await PhoneControl.decryptSecret(blob);
    return dec ?? '';
  }

  /// 串行链式保存：每次调用立即捕获当前状态快照，排队加密 Key 后依次写盘，
  /// 避免多次并发 save() 出现旧快照后写完覆盖新快照的问题。
  Future<void> save() {
    _syncSafetyGlobals();
    final prefs = _prefs;
    if (prefs == null) return Future<void>.value();
    final j = <String, dynamic>{
      'sessions': sessions.map((s) => s.toJson()).toList(),
      'channels': channels
          .map((c) => {
                'id': c.id,
                'name': c.name,
                'baseUrl': c.baseUrl,
                'model': c.model,
                // apiKey 明文不落盘，只写 apiKeyEnc
              })
          .toList(),
      'currentChannelId': currentChannelId,
      'currentSessionId': currentSessionId,
      'themeMode': themeMode,
      'fontScale': fontScale,
      'watchAutoSync': watchAutoSync,
      'focusCaptureMode': focusCaptureMode,
      'focusBlockOverlays': focusBlockOverlays,
      'thinkingEffort': thinkingEffort,
      'autoApproveAll': autoApproveAllTools,
      'permissionMode': permissionMode,
      'phoneConfirm': phoneConfirm,
      'fileAccessEnabled': fileAccessEnabled,
      'onboardingDone': onboardingDone,
      'askPermissionsOnLaunch': askPermissionsOnLaunch,
      'notifyOnEvents': notifyOnEvents,
      'unlimitedToolRounds': unlimitedToolRounds,
      'skydiveDslMode': skydiveDslMode,
      'noVisionModels': noVisionModels.toList(),
      'autoAllowed': autoAllowedTools.toList(),
      'memories': memories.map((e) => e.toJson()).toList(),
      'memoryEnabled': memoryEnabled,
      'skills': skills.map((e) => e.toJson()).toList(),
      'skillsSeeded': skillsSeeded,
      'floatingOverlay': floatingOverlayEnabled,
      'foregroundService': foregroundServiceEnabled,
      'notifyApproval': notificationApprovalEnabled,
      'normalToolSafety': normalToolSafetyEnabled,
      'paymentAppGuard': paymentAppGuard,
      'blockedPackages': blockedPackagesText,
    };
    final plainKeys = channels.map((c) => c.apiKey).toList();
    _saveChain = _saveChain.catchError((_) {}).then((_) async {
      final chList = j['channels'] as List;
      for (var i = 0; i < chList.length; i++) {
        (chList[i] as Map)['apiKeyEnc'] = await _encryptApiKey(plainKeys[i]);
      }
      await prefs.setString(_storageKey, jsonEncode(j));
    });
    return _saveChain;
  }

  // ---------- 会话 ----------

  List<ChatSession> get sortedSessions {
    final list = List<ChatSession>.from(sessions);
    list.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      return b.updatedAt.compareTo(a.updatedAt);
    });
    return list;
  }

  ChatSession? sessionById(String id) {
    for (final s in sessions) {
      if (s.id == id) return s;
    }
    return null;
  }

  ChatSession createSession({String title = '新对话'}) {
    final s = ChatSession(id: newId(), title: title);
    sessions.add(s);
    currentSessionId = s.id;
    save();
    notifyListeners();
    return s;
  }

  void touch(ChatSession s) {
    s.updatedAt = DateTime.now();
    // 用首条用户消息自动命名
    if (s.title == '新对话') {
      for (final m in s.messages) {
        if (m.role == 'user' && m.content.trim().isNotEmpty) {
          final t = m.content.trim().replaceAll('\n', ' ');
          s.title = t.length > 18 ? '${t.substring(0, 18)}…' : t;
          break;
        }
      }
    }
    save();
    notifyListeners();
  }

  void renameSession(ChatSession s, String title) {
    s.title = title.trim().isEmpty ? '未命名会话' : title.trim();
    save();
    notifyListeners();
  }

  void togglePin(ChatSession s) {
    s.pinned = !s.pinned;
    save();
    notifyListeners();
  }

  void deleteSession(ChatSession s) {
    sessions.remove(s);
    if (sessions.isEmpty) {
      sessions.add(ChatSession(id: newId()));
    }
    if (currentSessionId == s.id) {
      currentSessionId = sortedSessions.first.id;
    }
    save();
    notifyListeners();
  }

  ChatSession? get currentSession {
    final s = sessionById(currentSessionId ?? '');
    return s ?? (sessions.isEmpty ? null : sortedSessions.first);
  }

  void setCurrentSession(String id) {
    currentSessionId = id;
    save();
    notifyListeners();
  }

  // ---------- 渠道 ----------

  ModelChannel? get currentChannel {
    for (final c in channels) {
      if (c.id == currentChannelId) return c;
    }
    return channels.isEmpty ? null : channels.first;
  }

  void upsertChannel(ModelChannel c) {
    final i = channels.indexWhere((e) => e.id == c.id);
    if (i >= 0) {
      channels[i] = c;
    } else {
      channels.add(c);
    }
    currentChannelId ??= c.id;
    save();
    notifyListeners();
  }

  void removeChannel(String id) {
    channels.removeWhere((c) => c.id == id);
    if (currentChannelId == id) {
      currentChannelId = channels.isEmpty ? null : channels.first.id;
    }
    save();
    notifyListeners();
  }

  void selectChannel(String id) {
    currentChannelId = id;
    save();
    notifyListeners();
  }

  // ---------- 偏好 ----------

  void setThemeMode(String mode) {
    themeMode = mode;
    save();
    notifyListeners();
  }

  void setFontScale(double v) {
    fontScale = v;
    save();
    notifyListeners();
  }

  void setWatchAutoSync(bool v) {
    if (watchAutoSync == v) return;
    watchAutoSync = v;
    FocusModeBridge.syncEnabled(v);
    save();
    notifyListeners();
  }

  void setFocusCaptureMode(String mode) {
    final m = mode == 'projection' ? 'projection' : 'accessibility';
    if (focusCaptureMode == m) return;
    focusCaptureMode = m;
    FocusModeBridge.setCapturePreference(m);
    save();
    notifyListeners();
  }

  void setFocusBlockOverlays(bool v) {
    if (focusBlockOverlays == v) return;
    focusBlockOverlays = v;
    FocusModeBridge.setOverlayBlock(v);
    save();
    notifyListeners();
  }

  void setThinkingEffort(String v) {
    if (thinkingEffort == v) return;
    thinkingEffort = v;
    save();
    notifyListeners();
  }

  void setAutoApproveAllTools(bool v) {
    // 旧开关「自动同意所有工具」现在等价于权限档「完全权限」
    if (autoApproveAllTools == v) return;
    autoApproveAllTools = v;
    permissionMode = v ? permFull : permWorkspace;
    save();
    notifyListeners();
  }

  /// 设置「新对话默认」权限档（影响之后新开的对话；已单独设置权限档的会话保持不变）
  void setPermissionMode(String m) {
    final nm = normalizePermMode(m);
    if (permissionMode == nm) return;
    permissionMode = nm;
    autoApproveAllTools = nm == permFull;
    save();
    notifyListeners();
  }

  void setPhoneConfirm(String v) {
    final nv = normalizePhoneConfirm(v);
    if (phoneConfirm == nv) return;
    phoneConfirm = nv;
    save();
    notifyListeners();
  }

  void setFileAccessEnabled(bool v) {
    if (fileAccessEnabled == v) return;
    fileAccessEnabled = v;
    save();
    notifyListeners();
  }

  void setOnboardingDone(bool v) {
    if (onboardingDone == v) return;
    onboardingDone = v;
    save();
    notifyListeners();
  }

  /// 某个会话实际生效的权限档：会话单独设置过就用会话的，否则跟随「新对话默认」
  String effectivePermissionMode(ChatSession s) =>
      s.permissionMode.isEmpty ? permissionMode : normalizePermMode(s.permissionMode);

  /// 某个会话生效的审批策略
  PermissionPolicy policyFor(ChatSession s) => PermissionPolicy(
        mode: effectivePermissionMode(s),
        phoneConfirm: phoneConfirm,
      );

  /// 会话级权限档覆盖：'' = 跟随默认
  void setSessionPermissionMode(ChatSession s, String m) {
    s.permissionMode = m.isEmpty ? '' : normalizePermMode(m);
    touch(s);
    save();
    notifyListeners();
  }

  /// 会话级预设（standard / chat / ptc / minimal / creative / companion）
  void setSessionPreset(ChatSession s, String presetId) {
    s.preset = presetId;
    touch(s);
    save();
    notifyListeners();
  }

  void setAskPermissionsOnLaunch(bool v) {
    if (askPermissionsOnLaunch == v) return;
    askPermissionsOnLaunch = v;
    save();
    notifyListeners();
  }

  void setNotifyOnEvents(bool v) {
    if (notifyOnEvents == v) return;
    notifyOnEvents = v;
    save();
    notifyListeners();
  }

  void setUnlimitedToolRounds(bool v) {
    if (unlimitedToolRounds == v) return;
    unlimitedToolRounds = v;
    save();
    notifyListeners();
  }

  void setSkydiveDslMode(bool v) {
    if (skydiveDslMode == v) return;
    skydiveDslMode = v;
    save();
    notifyListeners();
  }

  void setFloatingOverlayEnabled(bool v) {
    floatingOverlayEnabled = v;
    if (!v) PhoneControl.hideTaskOverlay();
    save();
    notifyListeners();
  }

  void setForegroundServiceEnabled(bool v) {
    foregroundServiceEnabled = v;
    save();
    notifyListeners();
  }

  void setNotificationApprovalEnabled(bool v) {
    notificationApprovalEnabled = v;
    save();
    notifyListeners();
  }

  void setNormalToolSafetyEnabled(bool v) {
    normalToolSafetyEnabled = v;
    save();
    notifyListeners();
  }

  void setPaymentAppGuard(bool v) {
    paymentAppGuard = v;
    save();
    notifyListeners();
  }

  void setBlockedPackagesText(String v) {
    blockedPackagesText = v;
    save();
    notifyListeners();
  }

  /// 这个模型是否还能接收图片（true=可以试试把截图附给它；false=已知不支持）
  bool modelSeesImages(String model) => !noVisionModels.contains(model);

  /// 手动设置某模型是否「看不到图片」（设置页开关）：设为不支持后，DSL 截图/用户附图都用本机 OCR 文字回执；
  /// 设为支持则移出黑名单，下次请求直接附图片（若接口仍报 400 会自动重新加入黑名单）。
  void setModelNoVision(String model, bool noVision) {
    if (model.isEmpty) return;
    final changed =
        noVision ? noVisionModels.add(model) : noVisionModels.remove(model);
    if (changed) {
      save();
      notifyListeners();
    }
  }

  /// 记住某个模型不支持图片输入（下次不再把截图塞进请求）
  void markModelNoVision(String model) {
    if (model.isEmpty) return;
    if (noVisionModels.add(model)) {
      save();
      notifyListeners();
    }
  }

  void allowToolAlways(String name) {
    autoAllowedTools.add(name);
    save();
    notifyListeners();
  }

  void removeAutoAllowed(String name) {
    autoAllowedTools.remove(name);
    save();
    notifyListeners();
  }

  // ---------- 长期记忆 ----------

  static const int maxMemories = 120;

  /// 新增一条长期记忆；相同内容不重复存（挪到最前）。返回是否成功。
  bool addMemory(String text) {
    var t = text.trim();
    if (t.isEmpty) return false;
    if (t.length > 300) t = t.substring(0, 300);
    memories.removeWhere((m) => m.text == t);
    memories.insert(
      0,
      MemoryItem(id: newId(), text: t, createdAt: DateTime.now().millisecondsSinceEpoch),
    );
    if (memories.length > maxMemories) {
      memories.removeRange(maxMemories, memories.length);
    }
    save();
    notifyListeners();
    return true;
  }

  void removeMemory(String id) {
    memories.removeWhere((m) => m.id == id);
    save();
    notifyListeners();
  }

  /// 按关键词删除包含它的记忆，返回删掉的条数
  int removeMemoriesByKeyword(String keyword) {
    final k = keyword.trim();
    if (k.isEmpty) return 0;
    final before = memories.length;
    memories.removeWhere((m) => m.text.contains(k));
    final removed = before - memories.length;
    if (removed > 0) {
      save();
      notifyListeners();
    }
    return removed;
  }

  void clearMemories() {
    if (memories.isEmpty) return;
    memories.clear();
    save();
    notifyListeners();
  }

  void setMemoryEnabled(bool v) {
    if (memoryEnabled == v) return;
    memoryEnabled = v;
    save();
    notifyListeners();
  }

  /// 拼进系统提示词的记忆块
  String memoryPromptBlock() {
    if (!memoryEnabled || memories.isEmpty) return '';
    final buf = StringBuffer('\n【长期记忆（跨对话记住的用户偏好、事实与经验，请遵循）】\n');
    for (var i = 0; i < memories.length; i++) {
      buf.writeln('${i + 1}. ${memories[i].text}');
    }
    return buf.toString();
  }

  // ---------- 技能宏（本地回放，零模型轮次） ----------

  SkillItem? findSkill(String nameOrId) {
    final q = nameOrId.trim();
    if (q.isEmpty) return null;
    final lq = q.toLowerCase();
    for (final s in skills) {
      if (s.id == q) return s;
    }
    for (final s in skills) {
      if (s.name.toLowerCase() == lq || s.title == q || s.title.toLowerCase() == lq) {
        return s;
      }
    }
    return null;
  }

  void upsertSkill(SkillItem s) {
    final idx = skills.indexWhere((e) => e.id == s.id);
    if (idx >= 0) {
      skills[idx] = s;
    } else {
      final sameName = skills.indexWhere(
          (e) => e.name.toLowerCase() == s.name.trim().toLowerCase());
      if (sameName >= 0) {
        skills[sameName] = s;
      } else {
        skills.insert(0, s);
      }
    }
    skillsSeeded = true;
    save();
    notifyListeners();
  }

  void removeSkill(String id) {
    skills.removeWhere((s) => s.id == id);
    save();
    notifyListeners();
  }

  void setSkillEnabled(String id, bool enabled) {
    final s = findSkill(id);
    if (s == null || s.enabled == enabled) return;
    s.enabled = enabled;
    save();
    notifyListeners();
  }

  void recordSkillRun(String id, {required bool ok}) {
    final s = findSkill(id);
    if (s == null) return;
    s.useCount++;
    if (ok) {
      s.okCount++;
    } else {
      s.failCount++;
    }
    save();
    notifyListeners();
  }

  /// 返回 {ok, error} 风格校验；供工具与 UI 共用
  ({bool ok, String? error}) saveSkill({
    required String name,
    required String dsl,
    String? title,
    String? desc,
    Map<String, String>? params,
  }) {
    final defaults = <String, String>{...?params};
    for (final p in extractSkillParamNames(dsl)) {
      defaults.putIfAbsent(p, () => '');
    }
    final err = validateSkillDefinition(name: name, dsl: dsl, params: defaults);
    if (err != null) return (ok: false, error: err);
    final existing = findSkill(name.trim());
    final cleanTitle = ((title ?? existing?.title) ?? '').trim();
    final s = SkillItem(
      id: existing?.id ?? newId(),
      name: name.trim(),
      title: cleanTitle.isEmpty ? name.trim() : cleanTitle,
      desc: (desc ?? existing?.desc ?? '').trim(),
      dsl: dsl.trim(),
      params: defaults,
      enabled: true,
      builtin: false,
      createdAt: existing?.createdAt,
      useCount: existing?.useCount ?? 0,
      okCount: existing?.okCount ?? 0,
      failCount: existing?.failCount ?? 0,
    );
    upsertSkill(s);
    return (ok: true, error: null);
  }

  String skillsPromptBlock({bool dslMode = false}) {
    final list = skills.where((s) => s.enabled).toList();
    if (list.isEmpty) return '';
    final buf = StringBuffer(
        '\n【手机技能（已保存的可本地回放流程，优先复用，省去逐步看图决策）】\n');
    for (final s in list) {
      final pDesc = s.params.isEmpty
          ? '无参数'
          : s.params.entries.map((e) => '${e.key}=${e.value}').join(', ');
      buf.writeln('- ${s.name}（${s.title}）：${s.desc} 参数：$pDesc');
    }
    if (dslMode) {
      buf.write('调用格式：skill "技能名"（无参数）或 skill "技能名|key=value|key2=value2"（所有文本写英文双引号内，单独成批发）。'
          '技能会在本机连续跑完内部动作并把每步回执和最后截图回给你；执行失败会自动停在出错那一步。'
          '只有当现有技能不能覆盖当前局面时才自己逐步发 tap/ddz 等。\n');
    } else {
      buf.write('调用工具 skill_run（参数 {"name":"技能名","args":{"key":"value"}}）可本地连续回放技能；'
          'skill_list 查看全部技能；当用户要求「把刚才这套操作存成技能」时调用 skill_save。\n');
    }
    return buf.toString();
  }
}