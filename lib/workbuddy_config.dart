import 'package:shared_preferences/shared_preferences.dart';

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
    return sp.getString(_kLastPocResult) ?? '';
  }

  static Future<void> setLastPocResult(String v) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString(_kLastPocResult, v);
  }
}
