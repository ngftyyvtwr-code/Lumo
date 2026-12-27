import 'package:flutter/services.dart';

/// 深层权限（Shizuku 式 / 无线调试）桥：通过 Shizuku 获得 shell（uid 2000）级能力。
class ShizukuBridge {
  static const MethodChannel _channel = MethodChannel('pocket_agent/shizuku');

  /// 读取状态：{installed, running, authorized, version, uid, wirelessEnabled}
  static Future<Map<String, dynamic>> status() async {
    try {
      return await _channel.invokeMapMethod<String, dynamic>('status') ??
          <String, dynamic>{};
    } on MissingPluginException {
      return <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  /// 弹出 Shizuku 授权框，返回是否已授权。
  static Future<bool> requestPermission() async {
    try {
      return await _channel.invokeMethod<bool>('requestPermission') ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 打开系统的「无线调试」设置页。
  /// 返回 'wireless'=直达无线调试页，'development'=退回到开发者选项页，'failed'=打不开
  static Future<String> openWirelessDebugging() async {
    try {
      return await _channel.invokeMethod<String>('openWirelessDebugging') ?? 'failed';
    } on MissingPluginException {
      return 'failed';
    }
  }

  /// 打开 Shizuku（未安装时打开官方下载页）。
  static Future<bool> openShizuku() async {
    try {
      return await _channel.invokeMethod<bool>('openShizuku') ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 深层权限自检：{ok, uid, width, height, bytes, ms} 或 {ok:false, error}
  static Future<Map<String, dynamic>> selfTest() async {
    try {
      return await _channel.invokeMapMethod<String, dynamic>('selfTest') ??
          <String, dynamic>{'ok': false, 'error': '原生通道不可用'};
    } on MissingPluginException {
      return <String, dynamic>{'ok': false, 'error': '仅 Android 支持'};
    }
  }

  /// 用 shell 权限自动开启 Lumo 无障碍服务：{ok, message} 或 {ok:false, error}
  static Future<Map<String, dynamic>> enableAccessibility() async {
    try {
      return await _channel
              .invokeMapMethod<String, dynamic>('enableAccessibility') ??
          <String, dynamic>{'ok': false, 'error': '原生通道不可用'};
    } on MissingPluginException {
      return <String, dynamic>{'ok': false, 'error': '仅 Android 支持'};
    }
  }
}