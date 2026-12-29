import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/error_display.dart';

void main() {
  test('HTTP 401 映射为可读提示，不透出原始 JSON', () {
    final e = ApiException.fromHttp(
      401,
      '{"error":{"message":"Authentication Fails, Your api key: ****0000 is invalid","type":"authentication_error","request_id":"abc"}}',
    );
    expect(e.message,
        'API Key 无效或已过期，请核对当前渠道的 Key 是否为最新（设置页可看各渠道 Key 尾号）（HTTP 401）');
    expect(e.message.contains('request_id'), false);
    expect(e.message.contains('{'), false);
  });

  test('HTTP 400 附带服务端 message', () {
    final e = ApiException.fromHttp(400, '{"error":{"message":"Model Not Exist"}}');
    expect(e.message, startsWith('请求参数有误（HTTP 400）'));
    expect(e.message, contains('Model Not Exist'));
  });

  test('HTTP 404 提示检查 Base URL', () {
    final e = ApiException.fromHttp(404, 'not found');
    expect(e.message, contains('Base URL'));
  });

  test('describeError 处理超时与普通异常', () {
    expect(describeError(TimeoutException('x')), contains('超时'));
    expect(describeError(ApiException('boom')), 'boom');
  });
}