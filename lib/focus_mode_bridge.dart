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
