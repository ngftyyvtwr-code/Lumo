import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

Map<String, Object> wbPocAuditRecord({
  required bool ok,
  required int elapsedMs,
  required bool viaCopy,
}) =>
    {
      'schema': 1,
      'ok': ok,
      'elapsedMs': elapsedMs.clamp(0, 1 << 31),
      'viaCopy': viaCopy,
    };

/// WorkBuddy 界面驱动通道的配置项（独立 SharedPreferences 键，不改动 AppStore 数据结构）
class WbConfig {
  static const _kToolEnabled = 'wb_tool_enabled';
  static const _kTimeoutSec = 'wb_timeout_sec';
  static const _kFallbackDeepSeek = 'wb_fallback_deepseek';
  static const _kPreferCopy = 'wb_prefer_copy';
  static const _kLastPocResult = 'wb_last_poc_result';

  static Future<bool> toolEnabled() async {
    final sp = await SharedPreferences.getInstance();
    return sp.getBool(_kToolEnabled) ?? true;
  }

  static Future<void> setToolEnabled(bool v) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setBool(_kToolEnabled, v);
  }

  static Future<int> timeoutSec() async {
    final sp = await SharedPreferences.getInstance();
    return (sp.getInt(_kTimeoutSec) ?? 120).clamp(20, 300);
  }

  static Future<void> setTimeoutSec(int v) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setInt(_kTimeoutSec, v.clamp(20, 300));
  }

  static Future<bool> fallbackDeepSeek() async {
    final sp = await SharedPreferences.getInstance();
    return sp.getBool(_kFallbackDeepSeek) ?? true;
  }

  static Future<void> setFallbackDeepSeek(bool v) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setBool(_kFallbackDeepSeek, v);
  }

  static Future<bool> preferCopy() async {
    final sp = await SharedPreferences.getInstance();
    return sp.getBool(_kPreferCopy) ?? true;
  }

  static Future<void> setPreferCopy(bool v) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setBool(_kPreferCopy, v);
  }

  static Future<String> lastPocResult() async {
    final sp = await SharedPreferences.getInstance();
    final raw = sp.getString(_kLastPocResult);
    if (raw == null || raw.isEmpty) return '';
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return '';
      final record = Map<String, dynamic>.from(decoded);
      if (record['schema'] != 1 ||
          record['ok'] is! bool ||
          record['elapsedMs'] is! num ||
          record['viaCopy'] is! bool) {
        return '';
      }
      final elapsedMs = (record['elapsedMs'] as num).toInt();
      return '${record['ok'] == true ? '✅ 测试成功' : '❌ 测试失败'}\n'
          '耗时：${(elapsedMs / 1000).toStringAsFixed(1)}s · '
          '剪贴板全文：${record['viaCopy'] == true ? '是' : '否'} · '
          '回复内容未持久化';
    } catch (_) {
      // 旧版可能存过原始回复。忽略它，不再加载到页面。
      return '';
    }
  }

  static Future<void> setLastPocResult({
    required bool ok,
    required int elapsedMs,
    required bool viaCopy,
  }) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString(
        _kLastPocResult,
        jsonEncode(wbPocAuditRecord(
          ok: ok,
          elapsedMs: elapsedMs,
          viaCopy: viaCopy,
        )));
  }
}
