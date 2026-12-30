import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'assistant_turns.dart';
import 'continuity_preview.dart';
import 'continuity_protocol.dart';
import 'models.dart';
import 'p2_capsule.dart';

const _bundleType = 'lumo.continuity.checkpoint';
const _bundleVersion = 2;
const _deviceIdPattern = r'^dev_[A-Za-z0-9_-]{32}$';

/// Validated checkpoint content decrypted for an explicitly selected paired
/// peer. It contains no model credentials and cannot trigger old tool calls.
class ContinuityCheckpointBundle {
  final ContinuityHandoffOffer offer;
  final String sourceDeviceId;
  final String targetDeviceId;
  final String checkpointId;
  final String title;
  final String label;
  final int version;
  final int createdAt;
  final String permissionMode;
  final String preset;
  final List<ChatMessage> messages;

  ContinuityCheckpointBundle({
    required this.offer,
    required this.sourceDeviceId,
    required this.targetDeviceId,
    required this.checkpointId,
    required this.title,
    required this.label,
    required this.version,
    required this.createdAt,
    required this.permissionMode,
    required this.preset,
    required List<ChatMessage> messages,
  }) : messages = List<ChatMessage>.unmodifiable(messages);
}

/// P3-031 checkpoint payload wrapper over the existing P2 AES-GCM capsule.
/// The pairwise key is the capsule passphrase; only the encrypted capsule is
/// suitable for a later transport adapter.
class ContinuityCheckpointBundleCodec {
  static Future<String> seal({
    required String sourceDeviceId,
    required String targetDeviceId,
    required TaskCheckpoint checkpoint,
    required List<ChatMessage> messages,
    required List<int> pairwiseKey,
    required P2CapsuleCipher cipher,
    bool includePreviews = false,
    DateTime? now,
  }) async {
    _validateDeviceId(sourceDeviceId, 'sourceDeviceId');
    _validateDeviceId(targetDeviceId, 'targetDeviceId');
    if (sourceDeviceId == targetDeviceId || pairwiseKey.length < 32) {
      throw ArgumentError('配对设备或密钥无效');
    }
    if (checkpoint.messageCount != messages.length ||
        messages.any((message) => message.streaming) ||
        _digestMessages(messages.map((message) => message.toJson()).toList()) !=
            checkpoint.snapshotDigest) {
      throw StateError('检查点内容已变化或仍在生成');
    }

    if (messages.length > 500) throw const FormatException('最多可接续 500 条消息。');
    final issued = now ?? DateTime.now();
    final safeMessages = <Map<String, dynamic>>[];
    var bytes = 0;
    for (final message in messages) {
      final safe = await _safeMessageJson(message, includePreviews);
      bytes += utf8.encode(jsonEncode(safe)).length;
      if (bytes > P2CapsuleCodec.maxPlaintextBytes) {
        throw const FormatException('检查点太大，请减少消息或取消图片预览。');
      }
      safeMessages.add(_validateMessageJson(safe));
    }
    final digest = _digestMessages(safeMessages);
    final offer = ContinuityHandoffOffer.create(
      sourceDeviceId: sourceDeviceId,
      targetDeviceId: targetDeviceId,
      checkpointId: checkpoint.id,
      checkpointDigest: digest,
      sharedKey: pairwiseKey,
      now: issued,
      lifetime: const Duration(minutes: 10),
    );
    final state = <String, dynamic>{
      'type': _bundleType,
      'version': _bundleVersion,
      'sourceDeviceId': sourceDeviceId,
      'targetDeviceId': targetDeviceId,
      'createdAt': issued.millisecondsSinceEpoch,
      'offer': offer.toJson(),
      'checkpoint': <String, dynamic>{
        'id': checkpoint.id,
        'title': checkpoint.sessionTitle,
        'label': checkpoint.label,
        'version': checkpoint.version,
        'createdAt': checkpoint.createdAt,
        'permissionMode': checkpoint.permissionMode,
        'preset': checkpoint.preset,
        'sourceSnapshotDigest': checkpoint.snapshotDigest,
        'messageCount': safeMessages.length,
        'lastMessageId': safeMessages.isEmpty ? '' : safeMessages.last['id'],
        'payloadDigest': digest,
      },
      'messages': safeMessages,
    };
    return P2CapsuleCodec.seal(
      state: state,
      passphrase: _keyPassphrase(pairwiseKey),
      cipher: cipher,
      createdAt: state['createdAt'] as int,
    );
  }

  static Future<ContinuityCheckpointBundle> open({
    required String capsule,
    required String localDeviceId,
    required String expectedPeerDeviceId,
    required List<int> pairwiseKey,
    required P2CapsuleCipher cipher,
    DateTime? now,
  }) async {
    _validateDeviceId(localDeviceId, 'localDeviceId');
    _validateDeviceId(expectedPeerDeviceId, 'expectedPeerDeviceId');
    if (localDeviceId == expectedPeerDeviceId || pairwiseKey.length < 32) {
      throw const FormatException('配对设备或密钥无效');
    }
    final state = await P2CapsuleCodec.open(
      capsule: capsule,
      passphrase: _keyPassphrase(pairwiseKey),
      cipher: cipher,
    );
    const stateKeys = <String>{
      'type',
      'version',
      'sourceDeviceId',
      'targetDeviceId',
      'createdAt',
      'offer',
      'checkpoint',
      'messages',
    };
    if (state.length != stateKeys.length ||
        state.keys.any((key) => !stateKeys.contains(key)) ||
        state['type'] != _bundleType ||
        state['version'] != _bundleVersion) {
      throw const FormatException('检查点胶囊字段或版本不兼容');
    }
    final source = state['sourceDeviceId'];
    final target = state['targetDeviceId'];
    if (source != expectedPeerDeviceId || target != localDeviceId) {
      throw const FormatException('检查点不是发给本机的');
    }
    final rawOffer = state['offer'];
    if (rawOffer is! Map) throw const FormatException('缺少接续凭证');
    final offer = ContinuityHandoffOffer.fromJson(rawOffer);
    if (offer.sourceDeviceId != source ||
        offer.targetDeviceId != target ||
        offer.issuedAtMs != state['createdAt'] ||
        !offer.authenticates(pairwiseKey) ||
        offer.invalidTime(now ?? DateTime.now()) != null) {
      throw const FormatException('接续凭证已失效');
    }
    final checkpoint = state['checkpoint'];
    final rawMessages = state['messages'];
    if (checkpoint is! Map ||
        rawMessages is! List ||
        rawMessages.length > 500) {
      throw const FormatException('检查点内容格式错误或超出数量上限');
    }
    const checkpointKeys = <String>{
      'id',
      'title',
      'label',
      'version',
      'createdAt',
      'permissionMode',
      'preset',
      'sourceSnapshotDigest',
      'messageCount',
      'lastMessageId',
      'payloadDigest',
    };
    if (checkpoint.length != checkpointKeys.length ||
        checkpoint.keys
            .any((key) => key is! String || !checkpointKeys.contains(key))) {
      throw const FormatException('检查点元数据不兼容');
    }

    final id = _string(checkpoint['id'], maxLength: 128);
    final title = _string(checkpoint['title'], maxLength: 300);
    final label = _string(checkpoint['label'], maxLength: 80);
    final version = _integer(checkpoint['version'], min: 1);
    final createdAt = _integer(checkpoint['createdAt'], min: 1);
    final permissionMode = _string(checkpoint['permissionMode'], maxLength: 20);
    final preset = _string(checkpoint['preset'], maxLength: 32);
    final sourceDigest =
        _string(checkpoint['sourceSnapshotDigest'], maxLength: 64);
    final messageCount = _integer(checkpoint['messageCount'], min: 0, max: 500);
    final lastMessageId = _string(checkpoint['lastMessageId'], maxLength: 128);
    final payloadDigest = _string(checkpoint['payloadDigest'], maxLength: 64);
    if (offer.checkpointId != id ||
        offer.checkpointDigest != payloadDigest ||
        !_isDigest(sourceDigest) ||
        !_isDigest(payloadDigest) ||
        messageCount != rawMessages.length ||
        !const {'', 'readonly', 'workspace', 'full'}.contains(permissionMode) ||
        !const {'standard', 'chat', 'ptc', 'minimal', 'creative', 'companion'}
            .contains(preset)) {
      throw const FormatException('检查点值超出当前版本支持范围');
    }

    final safeMaps =
        rawMessages.map(_validateMessageJson).toList(growable: false);
    if (_digestMessages(safeMaps) != payloadDigest ||
        (safeMaps.isEmpty ? '' : safeMaps.last['id']) != lastMessageId) {
      throw const FormatException('检查点摘要不匹配');
    }
    final messages = safeMaps.map(_messageFromSafeJson).toList(growable: false);
    return ContinuityCheckpointBundle(
      offer: offer,
      sourceDeviceId: source,
      targetDeviceId: target,
      checkpointId: id,
      title: title,
      label: label,
      version: version,
      createdAt: createdAt,
      permissionMode: permissionMode,
      preset: preset,
      messages: messages,
    );
  }

  static Future<Map<String, dynamic>> _safeMessageJson(
      ChatMessage message, bool includePreviews) async {
    var role = message.role;
    var content = message.content;
    final previews = <String>[];
    if (isAssistantReceipt(message)) {
      role = 'assistant';
      content = '[历史操作回执，未传输截图和指令]';
    } else if (role == 'user') {
      final total = message.images.length + message.handoffPreviews.length;
      if (total > 0) {
        if (includePreviews) {
          previews.addAll(message.handoffPreviews);
          for (final path in message.images) {
            previews.add(await ContinuityPreview.fromFile(path));
          }
        }
        content = [
          if (content.isNotEmpty) content,
          includePreviews ? '[附 $total 张图片预览，仅供查看]' : '[已略去 $total 张图片]'
        ].join('\n');
      }
    }
    if (message.toolCall != null) {
      final action = message.toolCall!.name;
      content = [if (content.isNotEmpty) content, '[历史动作 $action，恢复后不会重放]']
          .join('\n');
    }
    if (role == 'tool') {
      role = 'assistant';
      content = '[历史工具结果，恢复后不会重放]\n$content';
    }
    if ((message.role == 'tool' ||
            message.toolCall != null ||
            isAssistantReceipt(message)) &&
        chatNeedsAttention(message)) {
      content = '⚠️ 历史操作未确认成功\n$content';
    }
    return {
      'id': message.id,
      'role': role,
      'content': content,
      'reasoning': '',
      'images': previews,
      'time': message.time.toIso8601String(),
    };
  }

  static Map<String, dynamic> _validateMessageJson(Object? raw) {
    const keys = {'id', 'role', 'content', 'reasoning', 'images', 'time'};
    if (raw is! Map ||
        raw.length != keys.length ||
        raw.keys.any((key) => key is! String || !keys.contains(key))) {
      throw const FormatException('消息字段不兼容');
    }
    final id = _string(raw['id'], maxLength: 128);
    final role = _string(raw['role'], maxLength: 16);
    final content = _string(raw['content'], maxLength: 64000);
    final reasoning = _string(raw['reasoning'], maxLength: 64000);
    final time = _string(raw['time'], maxLength: 64);
    final images = raw['images'];
    if (id.isEmpty ||
        !const {'user', 'assistant'}.contains(role) ||
        DateTime.tryParse(time) == null ||
        images is! List ||
        images.length > 16 ||
        (role != 'user' && images.isNotEmpty) ||
        images.any((value) => !ContinuityPreview.valid(value))) {
      throw const FormatException('消息内容超出当前版本支持范围');
    }
    return {
      'id': id,
      'role': role,
      'content': content,
      'reasoning': reasoning,
      'images': List<String>.from(images),
      'time': time,
    };
  }

  static ChatMessage _messageFromSafeJson(Map<String, dynamic> message) =>
      ChatMessage(
        id: message['id'] as String,
        role: message['role'] as String,
        userAuthored: message['role'] == 'user',
        content: message['content'] as String,
        handoffPreviews: List<String>.from(message['images'] as List),
        time: DateTime.parse(message['time'] as String),
      );

  static String _keyPassphrase(List<int> key) =>
      base64Url.encode(key).replaceAll('=', '');

  static String _digestMessages(List<Object?> messages) =>
      sha256.convert(utf8.encode(jsonEncode(messages))).toString();

  static String _string(Object? value, {required int maxLength}) {
    if (value is! String || value.length > maxLength) {
      throw const FormatException('检查点字符串字段无效');
    }
    return value;
  }

  static int _integer(Object? value, {required int min, int? max}) {
    if (value is! int || value < min || (max != null && value > max)) {
      throw const FormatException('检查点数字字段无效');
    }
    return value;
  }

  static bool _isDigest(String value) =>
      RegExp(r'^[0-9a-f]{64}$').hasMatch(value);

  static void _validateDeviceId(String value, String field) {
    if (!RegExp(_deviceIdPattern).hasMatch(value)) {
      throw ArgumentError.value(value, field);
    }
  }
}
