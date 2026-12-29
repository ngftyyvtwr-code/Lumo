import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/workbuddy_config.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('POC 持久记录只保存状态、耗时和复制方式', () async {
    await WbConfig.setLastPocResult(
      ok: true,
      elapsedMs: 1234,
      viaCopy: false,
    );
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('wb_last_poc_result')!;
    final record = jsonDecode(raw) as Map<String, dynamic>;

    expect(record.keys.toSet(), {'schema', 'ok', 'elapsedMs', 'viaCopy'});
    expect(record, {
      'schema': 1,
      'ok': true,
      'elapsedMs': 1234,
      'viaCopy': false,
    });
    expect(await WbConfig.lastPocResult(), contains('回复内容未持久化'));
  });

  test('旧版原始摘要不再读入页面', () async {
    SharedPreferences.setMockInitialValues({
      'wb_last_poc_result': '旧版原始回复：SYNTHETIC_SECRET_REPLY',
    });

    expect(await WbConfig.lastPocResult(), isEmpty);
  });
}
