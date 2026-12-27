import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/api.dart';
import 'package:pocket_agent/store.dart';

void main() {
  test('401 提示引导核对渠道 Key 尾号', () {
    final e = ApiException.fromHttp(401, '{"error":{"message":"invalid key"}}');
    expect(e.statusCode, 401);
    expect(e.message, contains('401'));
    expect(e.message, contains('Key 尾号'));
  });

  test('超时与连接失败提示分离，不再一律甩锅 Base URL', () {
    final t = describeError(TimeoutException('t'));
    expect(t, contains('思考强度'));
    expect(t, isNot(contains('检查网络或 Base URL')));

    final s = describeError(const SocketException('Connection refused'));
    expect(s, contains('网络连接失败'));
    expect(s, contains('Base URL'));
  });

  test('新装默认思考强度为关闭（none），防模型长思考超时', () {
    final store = AppStore();
    expect(store.thinkingEffort, 'none');
  });
}
