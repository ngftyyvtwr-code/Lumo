import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:crypto/crypto.dart';

import 'models.dart';
import 'model_nexus.dart';
import 'permission_policy.dart';
import 'focus_mode_bridge.dart';
import 'phone_control.dart';
import 'skills.dart';
import 'skydive/safety.dart';
import 'memory_vault.dart';
import 'dream.dart';

String newId() {
  final r = Random();
  return '${DateTime.now().microsecondsSinceEpoch}_${r.nextInt(99999)}';
}

/// 一条长期记忆
class MemoryItem {
  final String id;
  final String text;
  final int createdAt;
  final String layer;

  MemoryItem({
    required this.id,
    required this.text,
    required this.createdAt,
    this.layer = 'profile',
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'text': text,
        'createdAt': createdAt,
        'layer': layer,
      };

  factory MemoryItem.fromJson(Map<String, dynamic> j) => MemoryItem(
        id: (j['id'] ?? '') as String,
        text: (j['text'] ?? '') as String,
        createdAt: (j['createdAt'] as num?)?.toInt() ?? 0,
        layer: memoryLayerLabels.containsKey(j['layer'])
            ? j['layer'] as String
            : 'profile',
      );
}

class AppStore extends ChangeNotifier {
  static const _storageKey = 'pocket_agent_state_v1';
  static const _memoryVaultKey = 'pocket_agent_memory_vault_v1';

  AppStore({MemoryVaultCodec? memoryVaultCodec})
      : _memoryVaultCodec = memoryVaultCodec ??
            const MemoryVaultCodec(cipher: AndroidKeyStoreMemoryVaultCipher());

  final MemoryVaultCodec _memoryVaultCodec;

  final List<ChatSession> sessions = <ChatSession>[];
  final List<TaskCheckpoint> taskCheckpoints = <TaskCheckpoint>[];
  final List<PocketAppDefinition> pocketApps = <PocketAppDefinition>[];
  final List<TaskPlan> taskPlans = <TaskPlan>[];
  final dreamJournal = DreamJournal();
  final List<ModelChannel> channels = <ModelChannel>[];
  final Set<String> autoAllowedTools = <String>{};
  String? currentChannelId;
  String? currentSessionId;
  String modelRoutePolicy = 'manual';
  bool autoModelFailover = false;
  bool neuralCacheEnabled = false;
  final Map<String, int> _modelLatencyMs = <String, int>{};
  final Map<String, DateTime> _modelUnavailableUntil = <String, DateTime>{};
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

  /// 用户主动启用的任务小窗，默认关闭；与系统超级岛分开控制。
  bool taskMiniWindowEnabled = false;
  bool foregroundServiceEnabled = true;
  bool notificationApprovalEnabled = true;
  bool normalToolSafetyEnabled = true;
  bool paymentAppGuard = true;
  String blockedPackagesText = '';

  bool loaded = false;

  /// True when encrypted memory data could not be authenticated/decrypted.
  bool memoryVaultLocked = false;

  /// Legacy memories stay preserved and are read-only for new writes until
  /// Android Keystore encryption succeeds on a later launch.
  bool _legacyMemoryStorage = false;

  SharedPreferences? _prefs;

  // ---------- 持久化 ----------

  Future<void> load() async {
    _prefs = await SharedPreferences.getInstance();
    final raw = _prefs!.getString(_storageKey);
    Map<String, dynamic>? loadedState;
    List<Map<String, dynamic>> legacyMemoryRecords = <Map<String, dynamic>>[];
    if (raw != null && raw.isNotEmpty) {
      try {
        final j = jsonDecode(raw) as Map<String, dynamic>;
        loadedState = j;
        sessions
          ..clear()
          ..addAll(decodeChatSessions(j['sessions']));
        for (final session in sessions) {
          _recoverInterruptedTool(session);
        }
        final savedCheckpoints = j['taskCheckpoints'];
        if (savedCheckpoints is List) {
          taskCheckpoints
            ..clear()
            ..addAll(savedCheckpoints.whereType<Map>().map(
                (e) => TaskCheckpoint.fromJson(Map<String, dynamic>.from(e))));
        }
        final savedPocketApps = j['pocketApps'];
        if (savedPocketApps is List) {
          pocketApps
            ..clear()
            ..addAll(savedPocketApps
                .whereType<Map>()
                .map((e) =>
                    PocketAppDefinition.fromJson(Map<String, dynamic>.from(e)))
                .where((e) => e.id.isNotEmpty)
                .take(24)
                .map(_sanitizePocketApp));
        }
        dreamJournal.restore(j['dreamJournal']);
        final savedPlans = j['taskPlans'];
        if (savedPlans is List) {
          taskPlans
            ..clear()
            ..addAll(savedPlans
                .whereType<Map>()
                .map((e) => TaskPlan.fromJson(Map<String, dynamic>.from(e)))
                .where((e) => e.id.isNotEmpty)
                .take(100)
                .map(_sanitizeTaskPlan));
        }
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
            kind: (m['kind'] ?? 'openai') as String,
            costTier: ((m['costTier'] as num?)?.toInt() ?? 1).clamp(0, 2),
            privacyTier: (m['privacyTier'] as String?) ??
                inferModelPrivacyTier((m['baseUrl'] ?? '') as String),
          ));
        }
        _legacyKeyMigrationPending = needKeyMigration;
        currentChannelId = j['currentChannelId'] as String?;
        currentSessionId = j['currentSessionId'] as String?;
        modelRoutePolicy =
            modelRoutePolicyFrom(j['modelRoutePolicy']).storageValue;
        autoModelFailover = (j['autoModelFailover'] ?? false) == true;
        neuralCacheEnabled = (j['neuralCacheEnabled'] ?? false) == true;
        themeMode = (j['themeMode'] ?? 'system') as String;
        fontScale =
            ((j['fontScale'] as num?)?.toDouble() ?? 1.0).clamp(0.85, 1.3);
        watchAutoSync = (j['watchAutoSync'] as bool?) ?? true;
        focusCaptureMode = (j['focusCaptureMode'] == 'projection')
            ? 'projection'
            : 'accessibility';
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
            ((j['autoAllowed'] ?? const <dynamic>[]) as List)
                .map((e) => e.toString()));
        final legacyList = j['memories'];
        if (legacyList is List) {
          legacyMemoryRecords = legacyList
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
        memoryEnabled = (j['memoryEnabled'] ?? true) == true;
        skillsSeeded = j['skillsSeeded'] == true;
        skills
          ..clear()
          ..addAll(((j['skills'] ?? const <dynamic>[]) as List).map(
              (e) => SkillItem.fromJson(Map<String, dynamic>.from(e as Map))));
        floatingOverlayEnabled = (j['floatingOverlay'] ?? true) == true;
        taskMiniWindowEnabled = (j['taskMiniWindow'] ?? false) == true;
        foregroundServiceEnabled = (j['foregroundService'] ?? true) == true;
        notificationApprovalEnabled = (j['notifyApproval'] ?? true) == true;
        normalToolSafetyEnabled = (j['normalToolSafety'] ?? true) == true;
        paymentAppGuard = (j['paymentAppGuard'] ?? true) == true;
        blockedPackagesText = (j['blockedPackages'] ?? '').toString();
      } catch (_) {
        // 数据损坏时忽略，从空状态启动
      }
    }
    final encryptedMemories = _prefs!.getString(_memoryVaultKey);
    if (encryptedMemories != null && encryptedMemories.isNotEmpty) {
      final decoded = await _memoryVaultCodec.decodeRecords(encryptedMemories);
      if (decoded == null) {
        memoryVaultLocked = true;
      } else {
        memories
          ..clear()
          ..addAll(decoded.map((e) => MemoryItem.fromJson(e)));
        // A previous interrupted migration may leave both copies. Prefer the
        // authenticated vault and remove the legacy plaintext copy.
        if (loadedState?.containsKey('memories') == true) {
          loadedState!.remove('memories');
          await _prefs!.setString(_storageKey, jsonEncode(loadedState));
        }
      }
    } else if (legacyMemoryRecords.isNotEmpty) {
      memories
        ..clear()
        ..addAll(legacyMemoryRecords.map((e) => MemoryItem.fromJson(e)));
      _legacyMemoryStorage = true;
      final migrated = await _memoryVaultCodec.encodeRecords(
        memories.map((e) => e.toJson()).toList(),
      );
      if (migrated != null &&
          await _prefs!.setString(_memoryVaultKey, migrated)) {
        _legacyMemoryStorage = false;
        loadedState?.remove('memories');
        if (loadedState != null) {
          await _prefs!.setString(_storageKey, jsonEncode(loadedState));
        }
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
  Future<void> _memoryMutationChain = Future<void>.value();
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

  // Only repair a dangling final tool call. Never replay a side effect.
  void _recoverInterruptedTool(ChatSession session) {
    if (session.messages.isEmpty) return;
    final last = session.messages.last;
    final call = last.toolCall;
    if (last.role != 'assistant' ||
        call == null ||
        call.id.isEmpty ||
        last.toolResult != null ||
        !const {'pending', 'executing', 'allowed'}.contains(last.toolStatus)) {
      return;
    }
    const notice = '任务中断，未收到工具结果。请先核实当前状态，再决定如何继续。不要自动重复此操作。';
    last.toolStatus = 'interrupted';
    last.toolResult = notice;
    session.messages.add(ChatMessage(
      id: newId(),
      role: 'tool',
      toolCallId: call.id,
      content: notice,
    ));
  }

  /// 串行链式保存：每次调用立即捕获当前状态快照，排队加密 Key 后依次写盘，
  /// 避免多次并发 save() 出现旧快照后写完覆盖新快照的问题。
  Future<void> save({bool requireWrite = false}) {
    _syncSafetyGlobals();
    final prefs = _prefs;
    if (prefs == null && requireWrite) {
      return Future<void>.error(StateError('本地存储未初始化'));
    }
    if (prefs == null) return Future<void>.value();
    final j = <String, dynamic>{
      'sessions': sessions.map((s) => s.toJson()).toList(),
      'taskCheckpoints': taskCheckpoints.map((e) => e.toJson()).toList(),
      'pocketApps': pocketApps.map((e) => e.toJson()).toList(),
      'taskPlans': taskPlans.map((e) => e.toJson()).toList(),
      'dreamJournal': dreamJournal.toJson(),
      'channels': channels
          .map((c) => {
                'id': c.id,
                'name': c.name,
                'baseUrl': c.baseUrl,
                'model': c.model,
                'kind': c.kind,
                'costTier': c.costTier,
                'privacyTier': c.privacyTier,
                // apiKey 明文不落盘，只写 apiKeyEnc
              })
          .toList(),
      'currentChannelId': currentChannelId,
      'currentSessionId': currentSessionId,
      'modelRoutePolicy': modelRoutePolicy,
      'autoModelFailover': autoModelFailover,
      'neuralCacheEnabled': neuralCacheEnabled,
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
      'memoryEnabled': memoryEnabled,
      'skills': skills.map((e) => e.toJson()).toList(),
      'skillsSeeded': skillsSeeded,
      'floatingOverlay': floatingOverlayEnabled,
      'taskMiniWindow': taskMiniWindowEnabled,
      'foregroundService': foregroundServiceEnabled,
      'notifyApproval': notificationApprovalEnabled,
      'normalToolSafety': normalToolSafetyEnabled,
      'paymentAppGuard': paymentAppGuard,
      'blockedPackages': blockedPackagesText,
    };
    if (_legacyMemoryStorage) {
      j['memories'] = memories.map((e) => e.toJson()).toList();
    }
    final plainKeys = channels.map((c) => c.apiKey).toList();
    _saveChain = _saveChain.catchError((_) {}).then((_) async {
      // A snapshot may have been queued while a legacy-to-vault migration was
      // in progress. Never let that stale snapshot reintroduce plaintext.
      if (!_legacyMemoryStorage) j.remove('memories');
      final chList = j['channels'] as List;
      for (var i = 0; i < chList.length; i++) {
        (chList[i] as Map)['apiKeyEnc'] = await _encryptApiKey(plainKeys[i]);
      }
      final written = await prefs.setString(_storageKey, jsonEncode(j));
      if (!written && requireWrite) throw StateError('无法保存执行状态');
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

  /// Commit the entire approved copy at once. A remote session cannot choose
  /// local permissions, model, or a preset that enables actions.
  Future<ChatSession> addHandoffCopy(
      String title, List<ChatMessage> messages) async {
    final oldId = currentSessionId;
    final restored = ChatSession(
      id: newId(),
      title: title.trim().isEmpty ? '跨设备接续' : '$title · 接续',
      messages: messages.map((m) => ChatMessage.fromJson(m.toJson())).toList(),
      permissionMode: 'readonly',
      preset: 'chat',
    );
    sessions.add(restored);
    currentSessionId = restored.id;
    try {
      await save(requireWrite: true);
    } catch (_) {
      sessions.remove(restored);
      if (currentSessionId == restored.id) currentSessionId = oldId;
      try {
        await save(requireWrite: true);
      } catch (_) {}
      notifyListeners();
      rethrow;
    }
    notifyListeners();
    return restored;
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

  List<TaskCheckpoint> checkpointsForSession(String sessionId) =>
      taskCheckpoints.where((e) => e.sessionId == sessionId).toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

  TaskCheckpoint? createCheckpoint(ChatSession session, {String? label}) {
    if (session.messages.any((e) => e.streaming)) return null;
    final version = taskCheckpoints
            .where((e) => e.sessionId == session.id)
            .fold<int>(0, (value, e) => value > e.version ? value : e.version) +
        1;
    final safeLabel = label?.trim();
    final messages = session.messages;
    final checkpoint = TaskCheckpoint(
      id: newId(),
      sessionId: session.id,
      sessionTitle: session.title,
      label: safeLabel == null || safeLabel.isEmpty
          ? '检查点 v$version'
          : safeLabel.length > 80
              ? safeLabel.substring(0, 80)
              : safeLabel,
      version: version,
      createdAt: DateTime.now().millisecondsSinceEpoch,
      messageCount: messages.length,
      lastMessageId: messages.isEmpty ? '' : messages.last.id,
      snapshotDigest: _checkpointDigest(messages),
      permissionMode: session.permissionMode,
      preset: session.preset,
      channelId: currentChannelId ?? '',
    );
    taskCheckpoints.insert(0, checkpoint);
    if (taskCheckpoints.length > 120) {
      taskCheckpoints.removeRange(120, taskCheckpoints.length);
    }
    save();
    notifyListeners();
    return checkpoint;
  }

  bool checkpointAvailable(TaskCheckpoint checkpoint) {
    final source = sessionById(checkpoint.sessionId);
    if (source == null ||
        checkpoint.messageCount < 0 ||
        checkpoint.messageCount > source.messages.length) {
      return false;
    }
    if (checkpoint.messageCount > 0 &&
        source.messages[checkpoint.messageCount - 1].id !=
            checkpoint.lastMessageId) {
      return false;
    }
    return _checkpointDigest(
          source.messages.take(checkpoint.messageCount).toList(),
        ) ==
        checkpoint.snapshotDigest;
  }

  ChatSession? restoreCheckpoint(TaskCheckpoint checkpoint) {
    if (!checkpointAvailable(checkpoint)) return null;
    final source = sessionById(checkpoint.sessionId);
    if (source == null) return null;
    final messages = source.messages
        .take(checkpoint.messageCount)
        .map((e) => ChatMessage.fromJson(e.toJson()))
        .toList();
    final restored = ChatSession(
      id: newId(),
      title: '${checkpoint.sessionTitle} · v${checkpoint.version} 恢复版',
      messages: messages,
      permissionMode: checkpoint.permissionMode,
      preset: checkpoint.preset,
    );
    // Restore as a new branch: keep the source session intact so the action is
    // reversible, and never re-run phone, network, or other external actions.
    sessions.insert(0, restored);
    currentSessionId = restored.id;
    if (channels.any((e) => e.id == checkpoint.channelId)) {
      currentChannelId = checkpoint.channelId;
    }
    save();
    notifyListeners();
    return restored;
  }

  void removeCheckpoint(String id) {
    taskCheckpoints.removeWhere((e) => e.id == id);
    save();
    notifyListeners();
  }

  String _checkpointDigest(List<ChatMessage> messages) => sha256
      .convert(
          utf8.encode(jsonEncode(messages.map((e) => e.toJson()).toList())))
      .toString();

  PocketAppDefinition? pocketAppById(String id) {
    for (final app in pocketApps) {
      if (app.id == id) return app;
    }
    return null;
  }

  PocketAppDefinition? createPocketApp(String name, {String description = ''}) {
    if (pocketApps.length >= 24) return null;
    final now = DateTime.now().millisecondsSinceEpoch;
    final counterId = newId();
    final app = PocketAppDefinition(
      id: newId(),
      name: name.trim().isEmpty
          ? '未命名微应用'
          : name
              .trim()
              .substring(0, name.trim().length > 60 ? 60 : name.trim().length),
      description: description.trim().substring(
          0, description.trim().length > 240 ? 240 : description.trim().length),
      createdAt: now,
      updatedAt: now,
      components: [
        PocketAppComponent(
          id: newId(),
          type: 'text',
          label: '说明',
          text: '这是一个隔离的本地微应用。',
        ),
        PocketAppComponent(
          id: counterId,
          type: 'counter',
          label: '本地计数',
        ),
      ],
      state: {counterId: 0},
    );
    pocketApps.insert(0, app);
    save();
    notifyListeners();
    return app;
  }

  bool renamePocketApp(String id, String name, String description) {
    final app = pocketAppById(id);
    final title = name.trim();
    if (app == null || title.isEmpty) return false;
    app.name = title.substring(0, title.length > 60 ? 60 : title.length);
    final detail = description.trim();
    app.description =
        detail.substring(0, detail.length > 240 ? 240 : detail.length);
    app.updatedAt = DateTime.now().millisecondsSinceEpoch;
    save();
    notifyListeners();
    return true;
  }

  bool addPocketComponent(String appId, String type) {
    final app = pocketAppById(appId);
    if (app == null ||
        app.components.length >= 40 ||
        !PocketAppComponent.allowedTypes.contains(type)) {
      return false;
    }
    final id = newId();
    final labels = {
      'text': '说明文字',
      'input': '输入内容',
      'counter': '本地计数',
      'button': '点击计数',
      'divider': '',
    };
    final component = PocketAppComponent(
      id: id,
      type: type,
      label: labels[type] ?? '',
      text: type == 'text' ? '编辑这段说明文字。' : '',
    );
    app.components.add(component);
    if (type == 'counter' || type == 'button') app.state[id] = 0;
    app.updatedAt = DateTime.now().millisecondsSinceEpoch;
    save();
    notifyListeners();
    return true;
  }

  bool updatePocketComponent(
    String appId,
    String componentId, {
    required String label,
    required String text,
  }) {
    final app = pocketAppById(appId);
    if (app == null) return false;
    final index = app.components.indexWhere((e) => e.id == componentId);
    if (index < 0) return false;
    final old = app.components[index];
    app.components[index] = PocketAppComponent(
      id: old.id,
      type: old.type,
      label: label
          .trim()
          .substring(0, label.trim().length > 60 ? 60 : label.trim().length),
      text: text
          .trim()
          .substring(0, text.trim().length > 1000 ? 1000 : text.trim().length),
    );
    app.updatedAt = DateTime.now().millisecondsSinceEpoch;
    save();
    notifyListeners();
    return true;
  }

  bool removePocketComponent(String appId, String componentId) {
    final app = pocketAppById(appId);
    if (app == null) return false;
    final before = app.components.length;
    app.components.removeWhere((e) => e.id == componentId);
    if (before == app.components.length) return false;
    app.state.remove(componentId);
    app.updatedAt = DateTime.now().millisecondsSinceEpoch;
    save();
    notifyListeners();
    return true;
  }

  bool movePocketComponent(String appId, String componentId, int delta) {
    final app = pocketAppById(appId);
    if (app == null) return false;
    final index = app.components.indexWhere((e) => e.id == componentId);
    final target = index + delta;
    if (index < 0 || target < 0 || target >= app.components.length)
      return false;
    final item = app.components.removeAt(index);
    app.components.insert(target, item);
    app.updatedAt = DateTime.now().millisecondsSinceEpoch;
    save();
    notifyListeners();
    return true;
  }

  bool setPocketAppData(String appId, String componentId, Object? value) {
    final app = pocketAppById(appId);
    if (app == null) return false;
    PocketAppComponent? component;
    for (final entry in app.components) {
      if (entry.id == componentId) {
        component = entry;
        break;
      }
    }
    if (component == null ||
        (component.type != 'input' &&
            component.type != 'counter' &&
            component.type != 'button')) {
      return false;
    }
    if (component.type == 'input') {
      app.state[componentId] = (value ?? '').toString().substring(
          0,
          (value ?? '').toString().length > 1000
              ? 1000
              : (value ?? '').toString().length);
    } else {
      final integer = value is num ? value.toInt() : 0;
      app.state[componentId] = integer.clamp(0, 1000000);
    }
    app.updatedAt = DateTime.now().millisecondsSinceEpoch;
    save();
    notifyListeners();
    return true;
  }

  bool removePocketApp(String id) {
    final before = pocketApps.length;
    pocketApps.removeWhere((e) => e.id == id);
    if (before == pocketApps.length) return false;
    save();
    notifyListeners();
    return true;
  }

  PocketAppDefinition _sanitizePocketApp(PocketAppDefinition app) {
    app.name = app.name.trim().isEmpty ? '未命名微应用' : app.name.trim();
    if (app.name.length > 60) app.name = app.name.substring(0, 60);
    if (app.description.length > 240) {
      app.description = app.description.substring(0, 240);
    }
    final allowedIds = <String>{};
    app.components = app.components
        .where((e) => e.allowed && e.id.isNotEmpty && allowedIds.add(e.id))
        .take(40)
        .map((e) => PocketAppComponent(
              id: e.id,
              type: e.type,
              label: e.label.length > 60 ? e.label.substring(0, 60) : e.label,
              text: e.text.length > 1000 ? e.text.substring(0, 1000) : e.text,
            ))
        .toList();
    final validState = <String, dynamic>{};
    for (final component in app.components) {
      final value = app.state[component.id];
      if (component.type == 'input') {
        final text = value is String ? value : '';
        validState[component.id] =
            text.length > 1000 ? text.substring(0, 1000) : text;
      } else if (component.type == 'counter' || component.type == 'button') {
        final integer = value is num ? value.toInt() : 0;
        validState[component.id] = integer.clamp(0, 1000000);
      }
    }
    app.state = validState;
    return app;
  }

  TaskPlan? taskPlanById(String id) {
    for (final plan in taskPlans) {
      if (plan.id == id) return plan;
    }
    return null;
  }

  /// One durable snapshot for the complete, reviewed import. No partial per-plan saves.
  Future<void> commitCapsule(List<TaskPlan> plans,
      {String? theme, double? scale}) async {
    if (plans.length + taskPlans.length > 100 ||
        theme != null && !const {'system', 'light', 'dark'}.contains(theme) ||
        scale != null && (!scale.isFinite || scale < 0.85 || scale > 1.30)) {
      throw StateError('本机无法完整恢复此次迁移');
    }
    if (plans.isEmpty && theme == null && scale == null) return;
    final oldMode = themeMode;
    final oldScale = fontScale;
    taskPlans.insertAll(0, plans);
    if (theme != null) themeMode = theme;
    if (scale != null) fontScale = scale;
    try {
      await save(requireWrite: true);
    } catch (_) {
      taskPlans.removeWhere(plans.contains);
      if (themeMode == theme) themeMode = oldMode;
      if (fontScale == scale) fontScale = oldScale;
      try {
        await save(requireWrite: true);
      } catch (_) {}
      notifyListeners();
      throw StateError('未能保存迁移内容，已撤回本次变更');
    }
    notifyListeners();
  }

  TaskPlan? createTaskPlan({
    required String title,
    String details = '',
    String nextStep = '',
    String sourceType = 'manual',
    String sourceLabel = '手动创建',
    String sourceSessionId = '',
    String sourceMessageId = '',
  }) {
    final cleanTitle = title.trim();
    if (cleanTitle.isEmpty || taskPlans.length >= 100) return null;
    final now = DateTime.now().millisecondsSinceEpoch;
    final id = newId();
    final plan = TaskPlan(
      id: id,
      title: cleanTitle.substring(
          0, cleanTitle.length > 100 ? 100 : cleanTitle.length),
      details: _limitText(details.trim(), 1000),
      nextStep: _limitText(nextStep.trim(), 300),
      createdAt: now,
      updatedAt: now,
      sourceType: sourceType == 'conversation' ? 'conversation' : 'manual',
      sourceLabel: _limitText(
          sourceLabel.trim().isEmpty ? '手动创建' : sourceLabel.trim(), 160),
      sourceSessionId: sourceSessionId,
      sourceMessageId: sourceMessageId,
      events: [
        TaskPlanEvent(
          id: newId(),
          createdAt: now,
          type: 'created',
          detail: '计划已创建',
        ),
      ],
    );
    taskPlans.insert(0, plan);
    save();
    notifyListeners();
    return plan;
  }

  bool updateTaskPlanStatus(String id, String status) {
    const allowed = {'planned', 'active', 'paused', 'done'};
    final plan = taskPlanById(id);
    if (plan == null || !allowed.contains(status)) return false;
    if (plan.status == status) return true;
    final previous = plan.status;
    plan.status = status;
    final now = DateTime.now().millisecondsSinceEpoch;
    plan.updatedAt = now;
    plan.events.insert(
      0,
      TaskPlanEvent(
        id: newId(),
        createdAt: now,
        type: 'status',
        detail:
            '${_taskPlanStatusLabel(previous)} → ${_taskPlanStatusLabel(status)}',
      ),
    );
    if (plan.events.length > 100)
      plan.events.removeRange(100, plan.events.length);
    save();
    notifyListeners();
    return true;
  }

  bool updateTaskPlanNextStep(String id, String nextStep) {
    final plan = taskPlanById(id);
    if (plan == null) return false;
    final value = _limitText(nextStep.trim(), 300);
    if (plan.nextStep == value) return true;
    final now = DateTime.now().millisecondsSinceEpoch;
    plan.nextStep = value;
    plan.updatedAt = now;
    plan.events.insert(
      0,
      TaskPlanEvent(
        id: newId(),
        createdAt: now,
        type: 'next_step',
        detail: value.isEmpty ? '下一步已清空' : '下一步：$value',
      ),
    );
    if (plan.events.length > 100)
      plan.events.removeRange(100, plan.events.length);
    save();
    notifyListeners();
    return true;
  }

  bool removeTaskPlan(String id) {
    final before = taskPlans.length;
    taskPlans.removeWhere((e) => e.id == id);
    if (before == taskPlans.length) return false;
    save();
    notifyListeners();
    return true;
  }

  TaskPlan _sanitizeTaskPlan(TaskPlan plan) {
    const allowed = {'planned', 'active', 'paused', 'done'};
    if (!allowed.contains(plan.status)) plan.status = 'planned';
    plan.title = _limitText(
        plan.title.trim().isEmpty ? '未命名计划' : plan.title.trim(), 100);
    plan.details = _limitText(plan.details, 1000);
    plan.nextStep = _limitText(plan.nextStep, 300);
    plan.sourceType =
        plan.sourceType == 'conversation' ? 'conversation' : 'manual';
    plan.sourceLabel = _limitText(plan.sourceLabel, 160);
    plan.events = plan.events.take(100).toList();
    return plan;
  }

  String _taskPlanStatusLabel(String status) => switch (status) {
        'planned' => '计划中',
        'active' => '进行中',
        'paused' => '已暂停',
        'done' => '已完成',
        _ => status,
      };

  String _limitText(String value, int maxLength) =>
      value.length > maxLength ? value.substring(0, maxLength) : value;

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

  List<ModelChannel> modelRouteCandidates(
    ModelChannel primary, {
    bool allowAlternates = true,
  }) {
    if (!allowAlternates || !autoModelFailover || primary.isWorkBuddyUi) {
      return <ModelChannel>[primary];
    }
    final policy = modelRoutePolicyFrom(modelRoutePolicy);
    final now = DateTime.now();
    final unavailable = _modelUnavailableUntil.entries
        .where((entry) => entry.value.isAfter(now))
        .map((entry) => entry.key)
        .toSet();
    final fallbacks = ModelNexusRouter.rankFallbacks(
      channels: channels,
      primary: primary,
      policy: policy,
      latencyMs: _modelLatencyMs,
      unavailableIds: unavailable,
    );
    if (unavailable.contains(primary.id) && fallbacks.isNotEmpty) {
      return <ModelChannel>[...fallbacks, primary];
    }
    return <ModelChannel>[primary, ...fallbacks];
  }

  int? lastModelLatencyMs(String channelId) => _modelLatencyMs[channelId];

  void recordModelSuccess(String channelId, int elapsedMs) {
    _modelLatencyMs[channelId] = elapsedMs.clamp(1, 10 * 60 * 1000);
    _modelUnavailableUntil.remove(channelId);
  }

  void recordModelFailure(String channelId) {
    _modelUnavailableUntil[channelId] =
        DateTime.now().add(const Duration(seconds: 60));
  }

  void setModelRoutePolicy(String policy) {
    modelRoutePolicy = modelRoutePolicyFrom(policy).storageValue;
    save();
    notifyListeners();
  }

  void setAutoModelFailover(bool enabled) {
    if (autoModelFailover == enabled) return;
    autoModelFailover = enabled;
    save();
    notifyListeners();
  }

  void setNeuralCacheEnabled(bool enabled) {
    if (neuralCacheEnabled == enabled) return;
    neuralCacheEnabled = enabled;
    if (!enabled) modelResponseCache.clear();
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
  String effectivePermissionMode(ChatSession s) => s.permissionMode.isEmpty
      ? permissionMode
      : normalizePermMode(s.permissionMode);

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

  void setTaskMiniWindowEnabled(bool v) {
    if (taskMiniWindowEnabled == v) return;
    taskMiniWindowEnabled = v;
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
  bool get memoryUsesLegacyPlaintext => _legacyMemoryStorage;

  bool get memoryVaultEncrypted => !memoryVaultLocked && !_legacyMemoryStorage;

  Future<bool> addMemory(String text, {String layer = 'profile'}) =>
      _serializeMemoryMutation(() async {
        var t = text.trim();
        if (t.isEmpty ||
            memoryVaultLocked ||
            !memoryLayerLabels.containsKey(layer)) {
          return false;
        }
        if (t.length > 300) t = t.substring(0, 300);
        final normalized = t.replaceAll(RegExp(r'\s+'), ' ');
        final candidate = memories
            .where((m) =>
                m.layer != layer ||
                m.text.trim().toLowerCase() != normalized.toLowerCase())
            .toList();
        candidate.insert(
          0,
          MemoryItem(
            id: newId(),
            text: normalized,
            createdAt: DateTime.now().millisecondsSinceEpoch,
            layer: layer,
          ),
        );
        if (candidate.length > maxMemories) {
          candidate.removeRange(maxMemories, candidate.length);
        }
        return _persistMemoryCandidate(candidate);
      });

  Future<bool> removeMemory(String id) => _serializeMemoryMutation(() async {
        if (memoryVaultLocked) return false;
        final candidate = memories.where((m) => m.id != id).toList();
        if (candidate.length == memories.length) return false;
        return _persistMemoryCandidate(candidate, allowLegacyDelete: true);
      });

  /// 按关键词删除包含它的记忆，返回删掉的条数
  Future<int> removeMemoriesByKeyword(String keyword) =>
      _serializeMemoryMutation(() async {
        final k = keyword.trim();
        if (k.isEmpty || memoryVaultLocked) return 0;
        final candidate = memories.where((m) => !m.text.contains(k)).toList();
        final removed = memories.length - candidate.length;
        if (removed == 0) return 0;
        final saved =
            await _persistMemoryCandidate(candidate, allowLegacyDelete: true);
        return saved ? removed : 0;
      });

  Future<bool> clearMemories() => _serializeMemoryMutation(() async {
        if (memories.isEmpty && !memoryVaultLocked && !_legacyMemoryStorage) {
          return true;
        }
        final prefs = _prefs;
        if (prefs == null) return false;
        var cleared = false;
        _saveChain = _saveChain.catchError((_) {}).then((_) async {
          final removed = await prefs.remove(_memoryVaultKey);
          if (!removed) return;
          memories.clear();
          memoryVaultLocked = false;
          _legacyMemoryStorage = false;
          cleared = true;
          await _writeRootSnapshot(prefs, _snapshotForSave());
          notifyListeners();
        });
        await _saveChain;
        return cleared;
      });

  Future<bool> moveMemory(String id, String layer) =>
      _serializeMemoryMutation(() async {
        if (memoryVaultLocked || !memoryLayerLabels.containsKey(layer)) {
          return false;
        }
        final candidate = memories
            .map((m) => m.id == id
                ? MemoryItem(
                    id: m.id,
                    text: m.text,
                    createdAt: m.createdAt,
                    layer: layer)
                : m)
            .toList();
        return _persistMemoryCandidate(candidate);
      });

  /// Compresses only whitespace and exact duplicate entries locally.
  Future<int?> compactMemories() => _serializeMemoryMutation(() async {
        if (memoryVaultLocked) return null;
        final compacted = compactMemoryRecords(
          memories.map((e) => e.toJson()).toList(),
        ).map(MemoryItem.fromJson).toList();
        final removed = memories.length - compacted.length;
        final changed = compacted.length != memories.length ||
            List.generate(memories.length, (i) => i).any((i) =>
                memories[i].text != compacted[i].text ||
                memories[i].layer != compacted[i].layer);
        if (!changed) return 0;
        return await _persistMemoryCandidate(compacted) ? removed : null;
      });

  Future<T> _serializeMemoryMutation<T>(Future<T> Function() mutation) {
    final completer = Completer<T>();
    _memoryMutationChain =
        _memoryMutationChain.catchError((_) {}).then((_) async {
      try {
        completer.complete(await mutation());
      } catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    return completer.future;
  }

  String exportMemoriesJson({DateTime? exportedAt}) => memoryExportJson(
        memories.map((e) => e.toJson()).toList(),
        exportedAt: exportedAt ?? DateTime.now(),
      );

  Map<String, dynamic> _snapshotForSave() {
    final j = <String, dynamic>{
      'sessions': sessions.map((s) => s.toJson()).toList(),
      'taskCheckpoints': taskCheckpoints.map((e) => e.toJson()).toList(),
      'pocketApps': pocketApps.map((e) => e.toJson()).toList(),
      'taskPlans': taskPlans.map((e) => e.toJson()).toList(),
      'dreamJournal': dreamJournal.toJson(),
      'channels': channels
          .map((c) => {
                'id': c.id,
                'name': c.name,
                'baseUrl': c.baseUrl,
                'model': c.model,
                'kind': c.kind,
                'costTier': c.costTier,
                'privacyTier': c.privacyTier,
              })
          .toList(),
      'currentChannelId': currentChannelId,
      'currentSessionId': currentSessionId,
      'modelRoutePolicy': modelRoutePolicy,
      'autoModelFailover': autoModelFailover,
      'neuralCacheEnabled': neuralCacheEnabled,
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
      'memoryEnabled': memoryEnabled,
      'skills': skills.map((e) => e.toJson()).toList(),
      'skillsSeeded': skillsSeeded,
      'floatingOverlay': floatingOverlayEnabled,
      'taskMiniWindow': taskMiniWindowEnabled,
      'foregroundService': foregroundServiceEnabled,
      'notifyApproval': notificationApprovalEnabled,
      'normalToolSafety': normalToolSafetyEnabled,
      'paymentAppGuard': paymentAppGuard,
      'blockedPackages': blockedPackagesText,
    };
    if (_legacyMemoryStorage) {
      j['memories'] = memories.map((e) => e.toJson()).toList();
    }
    return j;
  }

  Future<void> _writeRootSnapshot(
    SharedPreferences prefs,
    Map<String, dynamic> j,
  ) async {
    if (!_legacyMemoryStorage) j.remove('memories');
    final chList = j['channels'] as List;
    for (var i = 0; i < chList.length && i < channels.length; i++) {
      (chList[i] as Map)['apiKeyEnc'] =
          await _encryptApiKey(channels[i].apiKey);
    }
    await prefs.setString(_storageKey, jsonEncode(j));
  }

  Future<bool> _persistMemoryCandidate(
    List<MemoryItem> candidate, {
    bool allowLegacyDelete = false,
  }) async {
    final prefs = _prefs;
    if (prefs == null || memoryVaultLocked) return false;
    final frozen = List<MemoryItem>.unmodifiable(candidate);
    var persisted = false;
    _saveChain = _saveChain.catchError((_) {}).then((_) async {
      final encoded = await _memoryVaultCodec.encodeRecords(
        frozen.map((e) => e.toJson()).toList(),
      );
      if (encoded != null && await prefs.setString(_memoryVaultKey, encoded)) {
        memories
          ..clear()
          ..addAll(frozen);
        _legacyMemoryStorage = false;
        persisted = true;
      } else if (allowLegacyDelete && _legacyMemoryStorage) {
        // Deletion remains available if Keystore is temporarily unavailable;
        // this only removes/updates already-legacy data and never adds content.
        memories
          ..clear()
          ..addAll(frozen);
        persisted = true;
      }
      if (persisted) {
        await _writeRootSnapshot(prefs, _snapshotForSave());
        notifyListeners();
      }
    });
    await _saveChain;
    return persisted;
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
      final label = memoryLayerLabels[memories[i].layer] ?? '资料';
      buf.writeln('${i + 1}. [$label] ${memories[i].text}');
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
      if (s.name.toLowerCase() == lq ||
          s.title == q ||
          s.title.toLowerCase() == lq) {
        return s;
      }
    }
    return null;
  }

  /// Replace exactly the reviewed item. No implicit name-based replacement.
  Future<void> commitReviewedSkill(SkillItem next,
      {required String? expected}) async {
    final index = skills.indexWhere((s) => s.id == next.id);
    final old = index < 0 ? null : skills[index];
    if ((old == null ? null : jsonEncode(old.toJson())) != expected ||
        next.builtin ||
        old?.builtin == true ||
        skills.any((s) =>
            s.id != next.id &&
            (s.name.toLowerCase() == next.name.trim().toLowerCase() ||
                s.id == next.name ||
                s.title.toLowerCase() == next.name.trim().toLowerCase()))) {
      throw StateError('技能名称冲突或内容已经变更，请重新审核');
    }
    final seeded = skillsSeeded;
    if (index >= 0) {
      skills[index] = next;
    } else {
      skills.insert(0, next);
    }
    skillsSeeded = true;
    try {
      await save(requireWrite: true);
    } catch (_) {
      final current = skills.indexOf(next);
      if (current >= 0) {
        if (old == null) {
          skills.removeAt(current);
          if (skills.isEmpty) skillsSeeded = seeded;
        } else {
          skills[current] = old;
        }
        // Repair the preferences cache too, even if the platform rejected the write.
        try {
          await save(requireWrite: true);
        } catch (_) {}
      }
      notifyListeners();
      throw StateError('本机未能保存技能，请检查存储后重试');
    }
    notifyListeners();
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
    final buf = StringBuffer('\n【手机技能（已保存的可本地回放流程，优先复用，省去逐步看图决策）】\n');
    for (final s in list) {
      final pDesc = s.params.isEmpty
          ? '无参数'
          : s.params.entries.map((e) => '${e.key}=${e.value}').join(', ');
      buf.writeln('- ${s.name}（${s.title}）：${s.desc} 参数：$pDesc');
    }
    if (dslMode) {
      buf.write(
          '调用格式：skill "技能名"（无参数）或 skill "技能名|key=value|key2=value2"（所有文本写英文双引号内，单独成批发）。'
          '技能会在本机连续跑完内部动作并把每步回执和最后截图回给你；执行失败会自动停在出错那一步。'
          '只有当现有技能不能覆盖当前局面时才自己逐步发 tap/ddz 等。\n');
    } else {
      buf.write(
          '调用工具 skill_run（参数 {"name":"技能名","args":{"key":"value"}}）可本地连续回放技能；'
          'skill_list 查看全部技能；当用户要求「把刚才这套操作存成技能」时调用 skill_save。\n');
    }
    return buf.toString();
  }
}
