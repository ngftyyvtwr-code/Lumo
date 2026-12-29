import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'api.dart';
import 'model_nexus.dart';
import 'models.dart';

class LensProfile {
  final String avatarName;
  final String responseStyle;

  const LensProfile({this.avatarName = 'Lumo', this.responseStyle = ''});

  LensProfile validated() {
    final name = avatarName.trim();
    final style = responseStyle.trim();
    if (name.isEmpty || name.length > 48 || style.length > 240) {
      throw ArgumentError('角色名称或交互偏好超出长度范围');
    }
    return LensProfile(avatarName: name, responseStyle: style);
  }
}

class LensConsent {
  final bool cameraGranted;
  final bool shareThisImageWithModel;

  const LensConsent({
    required this.cameraGranted,
    required this.shareThisImageWithModel,
  });

  bool get canCapture => cameraGranted;
  bool get canSend => cameraGranted && shareThisImageWithModel;
}

class P2LensAnalyzer {
  static Future<String> analyze({
    required ModelChannel channel,
    required LensProfile profile,
    required LensConsent consent,
    required List<int> imageBytes,
    required String mimeType,
    required String question,
    http.Client? requestClient,
    Duration deadline = const Duration(seconds: 60),
  }) async {
    if (!consent.canSend) throw StateError('需要本次摄像头和模型发送确认');
    if (channel.isWorkBuddyUi ||
        channel.model.trim().isEmpty ||
        channel.apiKey.trim().isEmpty ||
        !isSecureWorkstationBaseUrl(channel.baseUrl)) {
      throw StateError('当前模型渠道不可用于图像分析');
    }
    if (imageBytes.isEmpty || imageBytes.length > 5 * 1024 * 1024) {
      throw ArgumentError('图像为空或超过 5 MiB');
    }
    if (!const {'image/jpeg', 'image/png', 'image/webp'}.contains(mimeType)) {
      throw ArgumentError('图像格式不受支持');
    }
    final prompt = question.trim();
    if (prompt.isEmpty || prompt.length > 300) {
      throw ArgumentError('请输入 1–300 字的图像问题');
    }
    final persona = profile.validated();
    final client = requestClient ?? http.Client();
    try {
      final image = base64Encode(imageBytes);
      final response = StringBuffer();
      await for (final delta in ApiClient.chatStream(
        channel: channel,
        model: channel.model,
        requestClient: client,
        requireDone: true,
        maxOutputTokens: 512,
        messages: [
          {
            'role': 'system',
            'content':
                '你是 ${persona.avatarName}。只描述图像中可见的信息；不推断人物身份、敏感属性或画面外事实。${persona.responseStyle.isEmpty ? '' : '交互偏好：${persona.responseStyle}'}',
          },
          {
            'role': 'user',
            'content': [
              {'type': 'text', 'text': prompt},
              {
                'type': 'image_url',
                'image_url': {
                  'url': 'data:$mimeType;base64,$image',
                  'detail': 'low',
                },
              },
            ],
          },
        ],
      ).timeout(deadline)) {
        if (delta.toolCalls != null) throw const FormatException('图像分析不允许工具调用');
        response.write(delta.text);
        if (response.length > 12000) throw const FormatException('模型回答超出长度上限');
      }
      final text = response.toString().trim();
      if (text.isEmpty) throw const FormatException('模型没有返回可读内容');
      return text;
    } on TimeoutException {
      throw StateError('图像分析超时');
    } finally {
      if (requestClient == null) client.close();
    }
  }
}
