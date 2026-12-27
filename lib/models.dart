import 'dart:convert';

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
        id: (j['id'] ?? '') as String,
        name: (j['name'] ?? '') as String,
        arguments: (j['arguments'] ?? '{}') as String,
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
  String content;

  /// 模型的思考过程（接口返回的 reasoning_content）。
  /// 展示用；发起工具调用的那轮还要把它回传给接口（思考模式下缺了会 400）。
  String reasoning;
  List<String> images;
  ToolCallInfo? toolCall;
  String? toolCallId;
  String? toolStatus; // pending | allowed | denied
  String? toolResult;
  bool streaming;
  DateTime time;

  ChatMessage({
    required this.id,
    required this.role,
    this.content = '',
    this.reasoning = '',
    List<String>? images,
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
        'content': content,
        'reasoning': reasoning,
        'images': images,
        'toolCall': toolCall?.toJson(),
        'toolCallId': toolCallId,
        'toolStatus': toolStatus,
        'toolResult': toolResult,
        'time': time.toIso8601String(),
      };

  factory ChatMessage.fromJson(Map<String, dynamic> j) => ChatMessage(
        id: (j['id'] ?? '') as String,
        role: (j['role'] ?? 'assistant') as String,
        content: (j['content'] ?? '') as String,
        reasoning: (j['reasoning'] ?? '') as String,
        images: ((j['images'] ?? const <dynamic>[]) as List)
            .map((e) => e.toString())
            .toList(),
        toolCall: j['toolCall'] == null
            ? null
            : ToolCallInfo.fromJson(
                Map<String, dynamic>.from(j['toolCall'] as Map)),
        toolCallId: j['toolCallId'] as String?,
        toolStatus: j['toolStatus'] as String?,
        toolResult: j['toolResult'] as String?,
        time: DateTime.tryParse((j['time'] ?? '') as String) ?? DateTime.now(),
      );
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
        id: (j['id'] ?? '') as String,
        title: (j['title'] ?? '新对话') as String,
        pinned: (j['pinned'] ?? false) as bool,
        updatedAt:
            DateTime.tryParse((j['updatedAt'] ?? '') as String) ?? DateTime.now(),
        messages: ((j['messages'] ?? const <dynamic>[]) as List)
            .map((e) =>
                ChatMessage.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
        permissionMode: (j['permissionMode'] ?? '') as String,
        preset: (j['preset'] ?? 'standard') as String,
      );
}

/// 一个模型渠道（= 一个「主机」）
class ModelChannel {
  String id;
  String name;
  String baseUrl; // 形如 https://api.xxx.com/v1
  String apiKey;
  String model;
  String kind; // 'openai'（默认 API） | 'workbuddy_ui'（WorkBuddy App 界面驱动）

  ModelChannel({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    this.kind = 'openai',
  });

  bool get isWorkBuddyUi => kind == 'workbuddy_ui';

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'baseUrl': baseUrl,
        'apiKey': apiKey,
        'model': model,
        'kind': kind,
      };

  factory ModelChannel.fromJson(Map<String, dynamic> j) => ModelChannel(
        id: (j['id'] ?? '') as String,
        name: (j['name'] ?? '') as String,
        baseUrl: (j['baseUrl'] ?? '') as String,
        apiKey: (j['apiKey'] ?? '') as String,
        model: (j['model'] ?? '') as String,
        kind: (j['kind'] ?? 'openai') as String,
      );

  ModelChannel copy() => ModelChannel(
        id: id,
        name: name,
        baseUrl: baseUrl,
        apiKey: apiKey,
        model: model,
        kind: kind,
      );
}