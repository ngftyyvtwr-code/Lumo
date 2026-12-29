import 'package:flutter/services.dart';

class FocusModeBridge {
  static const MethodChannel _channel =
      MethodChannel('com.pocketagent.pocket_agent/focus_mode');

  static Future<bool> start() async =>
      await _channel.invokeMethod<bool>('start') ?? false;

  static Future<void> stop() => _channel.invokeMethod<void>('stop');

  static Future<bool> isRunning() async =>
      await _channel.invokeMethod<bool>('isRunning') ?? false;

  static Future<bool> isPaused() async =>
      await _channel.invokeMethod<bool>('isPaused') ?? false;

  static Future<void> syncEnabled(bool enabled) async {
    try {
      await _channel.invokeMethod<void>('syncEnabled', {'enabled': enabled});
    } on MissingPluginException {
      // The native capture service is available only on Android.
    }
  }

  static Future<Map<String, dynamic>> resourceStatus() async {
    try {
      return await _channel
              .invokeMapMethod<String, dynamic>('resourceStatus') ??
          {};
    } on MissingPluginException {
      return {};
    }
  }

  static Future<String> deliveryStatus() async =>
      await _channel.invokeMethod<String>('deliveryStatus') ?? '';

  /// 当前读屏通道：'accessibility' = 无障碍截图免投屏；'projection' = 系统屏幕共享；未运行为空。
  static Future<String> captureMode() async =>
      await _channel.invokeMethod<String>('captureMode') ?? '';

  /// 保存用户选择的读屏方式：'accessibility' = 无障碍截图（免投屏）；'projection' = 系统屏幕共享。
  static Future<void> setCapturePreference(String mode) async {
    try {
      await _channel
          .invokeMethod<void>('setPreferredCaptureMode', {'mode': mode});
    } on MissingPluginException {
      // The native capture service is available only on Android.
    }
  }

  /// 专注模式运行期间是否禁用 Lumo 自己的悬浮窗（悬浮光标等）。
  static Future<void> setOverlayBlock(bool enabled) async {
    try {
      await _channel
          .invokeMethod<void>('setOverlayBlock', {'enabled': enabled});
    } on MissingPluginException {
      // The native capture service is available only on Android.
    }
  }

  /// 免投屏读屏自检：截一帧当前屏幕并 OCR，返回 {ok, text, chars, width, height, ms} 或 {ok:false, error}。
  static Future<Map<String, dynamic>> probeAccessibilityRead() async =>
      await _channel
          .invokeMapMethod<String, dynamic>('probeAccessibilityRead') ??
      <String, dynamic>{};

  static Future<void> setPaused(bool paused) async {
    await _channel.invokeMethod<String>('setPaused', {'paused': paused});
  }

  static Future<Map<String, dynamic>> getIslandStatus() async =>
      await _channel.invokeMapMethod<String, dynamic>('getIslandStatus') ?? {};

  static Future<bool> requestNotificationPermission() async =>
      await _channel.invokeMethod<bool>('requestNotificationPermission') ??
      false;

  static Future<bool> sendIslandTest() async =>
      await _channel.invokeMethod<bool>('sendIslandTest') ?? false;

  static Future<void> openNotificationSettings() =>
      _channel.invokeMethod<void>('openNotificationSettings');
}
