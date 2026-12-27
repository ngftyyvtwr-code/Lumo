import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/api.dart';
import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/pages/chat_page.dart';
import 'package:pocket_agent/skydive/dsl.dart';

void main() {
  group('API 自动重试判定（跑不完任务的修复）', () {
    test('429 / 5xx / 超时 / 断连应自动重试', () {
      expect(isRetryableApiError(ApiException.fromHttp(429, '')), isTrue);
      expect(isRetryableApiError(ApiException.fromHttp(500, '')), isTrue);
      expect(isRetryableApiError(ApiException.fromHttp(503, '')), isTrue);
      expect(isRetryableApiError(TimeoutException('t')), isTrue);
      expect(isRetryableApiError(const SocketException('Connection reset by peer')),
          isTrue);
      expect(
          isRetryableApiError(ApiException('模型响应超时（60s 未返回首个数据包）')),
          isTrue);
    });

    test('401 / 403 Key 无效、400 参数错误不应盲目重试', () {
      expect(isRetryableApiError(ApiException.fromHttp(401, '')), isFalse);
      expect(isRetryableApiError(ApiException.fromHttp(403, '')), isFalse);
      expect(isRetryableApiError(ApiException.fromHttp(400, '')), isFalse);
      expect(isRetryableApiError(ApiException.fromHttp(404, '')), isFalse);
    });

    test('退避间隔递增且封顶', () {
      expect(apiRetryDelay(1), const Duration(seconds: 2));
      expect(apiRetryDelay(2), const Duration(seconds: 4));
      expect(apiRetryDelay(3), const Duration(seconds: 8));
      expect(apiRetryDelay(8), const Duration(seconds: 15));
    });
  });

  group('历史上下文噪音清洗', () {
    test('报错横幅与任务已停止提示不喂给模型', () {
      expect(
          isNonContextNoiseMessage(ChatMessage(
              id: '1', role: 'assistant', content: '⚠️ 请求失败：HTTP 401')),
          isTrue);
      expect(
          isNonContextNoiseMessage(ChatMessage(
              id: '2',
              role: 'assistant',
              content: '⏹ 任务已停止（原因：输入框停止按钮）。如需继续可回复「继续」')),
          isTrue);
      expect(
          isNonContextNoiseMessage(ChatMessage(
              id: '3',
              role: 'assistant',
              content: '🔄 网络波动，正在自动重试（第 1/3 次）…')),
          isTrue);
    });

    test('正常答复与用户消息绝不误删', () {
      expect(
          isNonContextNoiseMessage(ChatMessage(
              id: '4', role: 'assistant', content: '已完成本次练习，答对 9 题。')),
          isFalse);
      expect(
          isNonContextNoiseMessage(
              ChatMessage(id: '5', role: 'user', content: '继续')),
          isFalse);
    });
  });

  group('只说不做识别', () {
    test('短计划承诺文本识别为未完成，已完成总结不误伤', () {
      expect(looksLikeUnfinishedPlan('好的，我先帮你打开学习通，稍等。'), isTrue);
      expect(looksLikeUnfinishedPlan('接下来我将点击查看练习按钮'), isTrue);
      expect(looksLikeUnfinishedPlan('已完成！本次练习共 10 题，答对 9 题。'), isFalse);
      expect(looksLikeUnfinishedPlan('答案解析：${'详细讲解内容' * 40}'), isFalse);
    });
  });

  group('野生 DSML 标签清洗', () {
    test('截图中的 DSML calls 标签可转为纯 DSL（不含尖括号标签）', () {
      const raw = '<｜｜DSML｜｜calls>\n'
          '<｜｜DSML｜｜invoke name="shot">\n\n'
          '</｜｜DSML｜｜invoke>\n'
          '</｜｜DSML｜｜calls>';
      final script = tryConvertDsmlScript(raw);
      expect(script, isNotNull);
      expect(script, contains('shot'));
      expect(script, isNot(contains('DSML')));
      expect(script, isNot(contains('invoke')));
    });
  });
}
