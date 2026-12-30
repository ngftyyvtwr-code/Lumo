import 'dart:convert';

Map<String, dynamic>? _stringKeyedMap(Object? value) {
  if (value is! Map) return null;
  final result = <String, dynamic>{};
  for (final entry in value.entries) {
    if (entry.key is String) result[entry.key as String] = entry.value;
  }
  return result;
}

String _stringValue(Object? value, [String fallback = '']) =>
    value is String ? value : fallback;

String? _nullableStringValue(Object? value) => value is String ? value : null;

DateTime _dateTimeValue(Object? value) =>
    DateTime.tryParse(value is String ? value : '') ?? DateTime.now();

List<String> _stringListValue(Object? value) => value is List
    ? value.map((entry) => entry.toString()).toList()
    : <String>[];

ToolCallInfo? _toolCallValue(Object? value) {
  final map = _stringKeyedMap(value);
  return map == null ? null : ToolCallInfo.fromJson(map);
}

/// 一次工具调用
class ToolCallInfo {
  final String id;
  final String name;
  final String arguments;

  ToolCallInfo({required this.id, required this.name, required this.arguments});

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'arguments': arguments,
      };

  factory ToolCallInfo.fromJson(Map<String, dynamic> j) => ToolCallInfo(
        id: _stringValue(j['id']),
        name: _stringValue(j['name']),
        arguments: _stringValue(j['arguments'], '{}'),
      );

  String get prettyArgs {
    try {
      final v = jsonDecode(arguments);
      return const JsonEncoder.withIndent('  ').convert(v);
    } catch (_) {
      return arguments.isEmpty ? '{}' : arguments;
    }
  }
}

/// 一条消息
class ChatMessage {
  String id;
  String role; // user | assistant | tool
  // Some legacy device receipts also have role=user. A pasted quotation of
  // one must remain a new prompt even if it begins with the same marker.
  final bool userAuthored;
  String content;

  /// 模型的思考过程（接口返回的 reasoning_content）。
  /// 展示用；发起工具调用的那轮还要把它回传给接口（思考模式下缺了会 400）。
  String reasoning;
  List<String> images;
  // Display-only PNG previews from an approved handoff. These are never
  // interpreted as local file paths or appended to model and OCR requests.
  final List<String> handoffPreviews;
  ToolCallInfo? toolCall;
  String? toolCallId;
  String? toolStatus; // pending | allowed | denied
  String? toolResult;
  bool streaming;
  DateTime time;

  ChatMessage({
    required this.id,
    required this.role,
    this.userAuthored = false,
    this.content = '',
    this.reasoning = '',
    List<String>? images,
    this.handoffPreviews = const [],
    this.toolCall,
    this.toolCallId,
    this.toolStatus,
    this.toolResult,
    this.streaming = false,
    DateTime? time,
  })  : images = images ?? <String>[],
        time = time ?? DateTime.now();

  Map<String, dynamic> toJson() => {
        'id': id,
        'role': role,
        if (userAuthored) 'userAuthored': true,
        'content': content,
        'reasoning': reasoning,
        'images': images,
        if (handoffPreviews.isNotEmpty) 'handoffPreviews': handoffPreviews,
        'toolCall': toolCall?.toJson(),
        'toolCallId': toolCallId,
        'toolStatus': toolStatus,
        'toolResult': toolResult,
        'time': time.toIso8601String(),
      };

  factory ChatMessage.fromJson(Map<String, dynamic> j) => ChatMessage(
        id: _stringValue(j['id']),
        role: _stringValue(j['role'], 'assistant'),
        userAuthored: j['userAuthored'] == true,
        content: _stringValue(j['content']),
        reasoning: _stringValue(j['reasoning']),
        images: _stringListValue(j['images']),
        handoffPreviews: _stringListValue(j['handoffPreviews']),
        toolCall: _toolCallValue(j['toolCall']),
        toolCallId: _nullableStringValue(j['toolCallId']),
        toolStatus: _nullableStringValue(j['toolStatus']),
        toolResult: _nullableStringValue(j['toolResult']),
        time: _dateTimeValue(j['time']),
      );
}

List<ChatMessage> _decodeMessages(Object? value) {
  if (value is! List) return <ChatMessage>[];
  return value
      .map(_stringKeyedMap)
      .whereType<Map<String, dynamic>>()
      .map(ChatMessage.fromJson)
      .toList();
}

/// 一个会话
class ChatSession {
  String id;
  String title;
  bool pinned;
  DateTime updatedAt;
  List<ChatMessage> messages;

  /// 本次对话的权限档覆盖：'' = 跟随「新对话默认」；否则 readonly / workspace / full
  String permissionMode;

  /// 本次对话的预设：standard / chat / ptc / minimal / creative / companion
  String preset;

  ChatSession({
    required this.id,
    this.title = '新对话',
    this.pinned = false,
    DateTime? updatedAt,
    List<ChatMessage>? messages,
    this.permissionMode = '',
    this.preset = 'standard',
  })  : updatedAt = updatedAt ?? DateTime.now(),
        messages = messages ?? <ChatMessage>[];

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'pinned': pinned,
        'updatedAt': updatedAt.toIso8601String(),
        'messages': messages.map((m) => m.toJson()).toList(),
        if (permissionMode.isNotEmpty) 'permissionMode': permissionMode,
        if (preset != 'standard') 'preset': preset,
      };

  factory ChatSession.fromJson(Map<String, dynamic> j) => ChatSession(
        id: _stringValue(j['id']),
        title: _stringValue(j['title'], '新对话'),
        pinned: j['pinned'] is bool ? j['pinned'] as bool : false,
        updatedAt: _dateTimeValue(j['updatedAt']),
        messages: _decodeMessages(j['messages']),
        permissionMode: _stringValue(j['permissionMode']),
        preset: _stringValue(j['preset'], 'standard'),
      );
}

/// Versioned pointer to a stable prefix of a local conversation. The snapshot
/// digest detects if earlier messages were edited or cleared before replay.
class TaskCheckpoint {
  final String id;
  final String sessionId;
  final String sessionTitle;
  final String label;
  final int version;
  final int createdAt;
  final int messageCount;
  final String lastMessageId;
  final String snapshotDigest;
  final String permissionMode;
  final String preset;
  final String channelId;

  const TaskCheckpoint({
    required this.id,
    required this.sessionId,
    required this.sessionTitle,
    required this.label,
    required this.version,
    required this.createdAt,
    required this.messageCount,
    required this.lastMessageId,
    required this.snapshotDigest,
    required this.permissionMode,
    required this.preset,
    required this.channelId,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'sessionId': sessionId,
        'sessionTitle': sessionTitle,
        'label': label,
        'version': version,
        'createdAt': createdAt,
        'messageCount': messageCount,
        'lastMessageId': lastMessageId,
        'snapshotDigest': snapshotDigest,
        'permissionMode': permissionMode,
        'preset': preset,
        'channelId': channelId,
      };

  factory TaskCheckpoint.fromJson(Map<String, dynamic> j) => TaskCheckpoint(
        id: _stringValue(j['id']),
        sessionId: _stringValue(j['sessionId']),
        sessionTitle: _stringValue(j['sessionTitle'], '已保存任务'),
        label: _stringValue(j['label'], '检查点'),
        version: (j['version'] as num?)?.toInt() ?? 1,
        createdAt: (j['createdAt'] as num?)?.toInt() ?? 0,
        messageCount: (j['messageCount'] as num?)?.toInt() ?? 0,
        lastMessageId: _stringValue(j['lastMessageId']),
        snapshotDigest: _stringValue(j['snapshotDigest']),
        permissionMode: _stringValue(j['permissionMode']),
        preset: _stringValue(j['preset'], 'standard'),
        channelId: _stringValue(j['channelId']),
      );
}

/// Declarative component for a local Pocket App. Components contain no code;
/// runtime behavior is selected from the app's fixed allow-list.
class PocketAppComponent {
  static const allowedTypes = <String>{
    'text',
    'input',
    'counter',
    'button',
    'divider',
  };

  final String id;
  final String type;
  final String label;
  final String text;

  const PocketAppComponent({
    required this.id,
    required this.type,
    required this.label,
    this.text = '',
  });

  bool get allowed => allowedTypes.contains(type);

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': type,
        'label': label,
        'text': text,
      };

  factory PocketAppComponent.fromJson(Map<String, dynamic> j) =>
      PocketAppComponent(
        id: _stringValue(j['id']),
        type: _stringValue(j['type']),
        label: _stringValue(j['label']),
        text: _stringValue(j['text']),
      );
}

/// A local micro-app definition and its private, per-app state namespace.
class PocketAppDefinition {
  final String id;
  String name;
  String description;
  int createdAt;
  int updatedAt;
  List<PocketAppComponent> components;
  Map<String, dynamic> state;

  PocketAppDefinition({
    required this.id,
    required this.name,
    this.description = '',
    required this.createdAt,
    required this.updatedAt,
    List<PocketAppComponent>? components,
    Map<String, dynamic>? state,
  })  : components = components ?? <PocketAppComponent>[],
        state = state ?? <String, dynamic>{};

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'description': description,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
        'components': components.map((e) => e.toJson()).toList(),
        'state': state,
      };

  factory PocketAppDefinition.fromJson(Map<String, dynamic> j) {
    final rawComponents = j['components'];
    final rawState = _stringKeyedMap(j['state']) ?? <String, dynamic>{};
    return PocketAppDefinition(
      id: _stringValue(j['id']),
      name: _stringValue(j['name'], '未命名微应用'),
      description: _stringValue(j['description']),
      createdAt: (j['createdAt'] as num?)?.toInt() ?? 0,
      updatedAt: (j['updatedAt'] as num?)?.toInt() ?? 0,
      components: rawComponents is List
          ? rawComponents
              .whereType<Map>()
              .map((e) =>
                  PocketAppComponent.fromJson(Map<String, dynamic>.from(e)))
              .where((e) => e.allowed && e.id.isNotEmpty)
              .take(40)
              .toList()
          : <PocketAppComponent>[],
      state: rawState,
    );
  }
}

class TaskPlanEvent {
  final String id;
  final int createdAt;
  final String type;
  final String detail;

  const TaskPlanEvent({
    required this.id,
    required this.createdAt,
    required this.type,
    required this.detail,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'createdAt': createdAt,
        'type': type,
        'detail': detail,
      };

  factory TaskPlanEvent.fromJson(Map<String, dynamic> j) => TaskPlanEvent(
        id: _stringValue(j['id']),
        createdAt: (j['createdAt'] as num?)?.toInt() ?? 0,
        type: _stringValue(j['type'], 'note'),
        detail: _stringValue(j['detail']),
      );
}

/// Long-term goal with a small local change log and an explicit source pointer.
class TaskPlan {
  final String id;
  String title;
  String details;
  String nextStep;
  String status; // planned | active | paused | done
  int createdAt;
  int updatedAt;
  String sourceType; // manual | conversation
  String sourceLabel;
  String sourceSessionId;
  String sourceMessageId;
  List<TaskPlanEvent> events;

  TaskPlan({
    required this.id,
    required this.title,
    this.details = '',
    this.nextStep = '',
    this.status = 'planned',
    required this.createdAt,
    required this.updatedAt,
    this.sourceType = 'manual',
    this.sourceLabel = '手动创建',
    this.sourceSessionId = '',
    this.sourceMessageId = '',
    List<TaskPlanEvent>? events,
  }) : events = events ?? <TaskPlanEvent>[];

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'details': details,
        'nextStep': nextStep,
        'status': status,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
        'sourceType': sourceType,
        'sourceLabel': sourceLabel,
        'sourceSessionId': sourceSessionId,
        'sourceMessageId': sourceMessageId,
        'events': events.map((e) => e.toJson()).toList(),
      };

  factory TaskPlan.fromJson(Map<String, dynamic> j) {
    final rawEvents = j['events'];
    return TaskPlan(
      id: _stringValue(j['id']),
      title: _stringValue(j['title'], '未命名计划'),
      details: _stringValue(j['details']),
      nextStep: _stringValue(j['nextStep']),
      status: _stringValue(j['status'], 'planned'),
      createdAt: (j['createdAt'] as num?)?.toInt() ?? 0,
      updatedAt: (j['updatedAt'] as num?)?.toInt() ?? 0,
      sourceType: _stringValue(j['sourceType'], 'manual'),
      sourceLabel: _stringValue(j['sourceLabel'], '手动创建'),
      sourceSessionId: _stringValue(j['sourceSessionId']),
      sourceMessageId: _stringValue(j['sourceMessageId']),
      events: rawEvents is List
          ? rawEvents
              .whereType<Map>()
              .map((e) => TaskPlanEvent.fromJson(Map<String, dynamic>.from(e)))
              .take(100)
              .toList()
          : <TaskPlanEvent>[],
    );
  }
}

/// Decodes recoverable chat sessions while skipping malformed list entries.
/// Each session and message is handled independently so one damaged record
/// cannot discard its valid siblings.
List<ChatSession> decodeChatSessions(Object? value) {
  if (value is! List) return <ChatSession>[];
  return value
      .map(_stringKeyedMap)
      .whereType<Map<String, dynamic>>()
      .map(ChatSession.fromJson)
      .toList();
}

/// 一个模型渠道（= 一个「主机」）
String inferModelPrivacyTier(String baseUrl) {
  final normalized = baseUrl.trim().startsWith('http://') ||
          baseUrl.trim().startsWith('https://')
      ? baseUrl.trim()
      : 'https://${baseUrl.trim()}';
  final host = Uri.tryParse(normalized)?.host.toLowerCase().replaceAll(
        RegExp(r'^\[|\]$'),
        '',
      );
  if (host == 'localhost' ||
      host == '127.0.0.1' ||
      host == '::1' ||
      (host?.endsWith('.local') ?? false)) {
    return 'local';
  }
  return 'cloud';
}

class ModelChannel {
  String id;
  String name;
  String baseUrl; // 形如 https://api.xxx.com/v1
  String apiKey;
  String model;
  String kind; // openai | workstation | workbuddy_ui
  int costTier; // 0 低 | 1 中 | 2 高（用户估计，不查询供应商价格）
  String privacyTier; // local | trusted | cloud（用户标记）

  ModelChannel({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    this.kind = 'openai',
    this.costTier = 1,
    String? privacyTier,
  }) : privacyTier = privacyTier ?? inferModelPrivacyTier(baseUrl);

  bool get isWorkBuddyUi => kind == 'workbuddy_ui';
  bool get isWorkstation => kind == 'workstation';

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'baseUrl': baseUrl,
        'apiKey': apiKey,
        'model': model,
        'kind': kind,
        'costTier': costTier,
        'privacyTier': privacyTier,
      };

  factory ModelChannel.fromJson(Map<String, dynamic> j) => ModelChannel(
        id: (j['id'] ?? '') as String,
        name: (j['name'] ?? '') as String,
        baseUrl: (j['baseUrl'] ?? '') as String,
        apiKey: (j['apiKey'] ?? '') as String,
        model: (j['model'] ?? '') as String,
        kind: (j['kind'] ?? 'openai') as String,
        costTier: ((j['costTier'] as num?)?.toInt() ?? 1).clamp(0, 2),
        privacyTier: (j['privacyTier'] as String?) ??
            inferModelPrivacyTier((j['baseUrl'] ?? '') as String),
      );

  ModelChannel copy() => ModelChannel(
        id: id,
        name: name,
        baseUrl: baseUrl,
        apiKey: apiKey,
        model: model,
        kind: kind,
        costTier: costTier,
        privacyTier: privacyTier,
      );
}
