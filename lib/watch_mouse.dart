import 'dart:convert';

import 'package:flutter/services.dart';

/// 「手表鼠标（腕上触控板）」状态。
/// 手机端在屏幕上画一个无障碍悬浮光标，并监听 18765 端口的 HTTP 控制接口；
/// 手表（或任何同局域网设备）打开手机给出的地址，用触控板滑动/点击来控制手机。
class WatchMouseStatus {
  final bool ok;
  final bool running;
  final bool accessibility;
  final int port;
  final bool visible;
  final double x;
  final double y;
  final double sizeDp;
  final double speed;
  final List<String> ips;
  final String error;

  // 小米手环互联桥（小米穿戴 SDK）状态
  final bool bandStarted;
  final bool bandConnected;
  final String bandName;
  final bool? bandWearAppInstalled;
  final int bandRxCount;
  final String bandError;

  const WatchMouseStatus({
    required this.ok,
    required this.running,
    required this.accessibility,
    required this.port,
    required this.visible,
    required this.x,
    required this.y,
    required this.sizeDp,
    required this.speed,
    required this.ips,
    required this.error,
    this.bandStarted = false,
    this.bandConnected = false,
    this.bandName = '',
    this.bandWearAppInstalled,
    this.bandRxCount = 0,
    this.bandError = '',
  });

  factory WatchMouseStatus.fromMap(Map m) {
    final rawIps = m['ips'];
    final ips = <String>[];
    if (rawIps is List) {
      for (final e in rawIps) {
        if (e != null && '$e'.isNotEmpty) ips.add('$e');
      }
    }
    final band = (m['band'] is Map) ? Map<String, dynamic>.from(m['band'] as Map) : null;
    return WatchMouseStatus(
      ok: m['ok'] == true,
      running: m['running'] == true,
      accessibility: m['accessibility'] == true,
      port: (m['port'] is num) ? (m['port'] as num).toInt() : 18765,
      visible: m['visible'] == true,
      x: (m['x'] is num) ? (m['x'] as num).toDouble() : 0,
      y: (m['y'] is num) ? (m['y'] as num).toDouble() : 0,
      sizeDp: (m['size_dp'] is num) ? (m['size_dp'] as num).toDouble() : 36,
      speed: (m['speed'] is num) ? (m['speed'] as num).toDouble() : 1.5,
      ips: ips,
      error: (m['error'] ?? '').toString(),
      bandStarted: band?['started'] == true,
      bandConnected: band?['connected'] == true,
      bandName: (band?['node_name'] ?? '').toString(),
      bandWearAppInstalled: (band?['wear_app_installed'] is bool)
          ? band!['wear_app_installed'] as bool
          : null,
      bandRxCount: (band?['rx_count'] is num) ? (band!['rx_count'] as num).toInt() : 0,
      bandError: (band?['error'] ?? band?['sdk_error'] ?? '').toString(),
    );
  }

  factory WatchMouseStatus.error(String msg) => WatchMouseStatus(
        ok: false,
        running: false,
        accessibility: false,
        port: 18765,
        visible: false,
        x: 0,
        y: 0,
        sizeDp: 36,
        speed: 1.5,
        ips: const [],
        error: msg,
      );

  /// 手表浏览器要打开的地址
  List<String> get urls => ips.map((ip) => 'http://$ip:$port').toList();
}

class WatchMouse {
  static const MethodChannel _ch = MethodChannel('pocket_agent/accessibility');

  static Future<WatchMouseStatus> _call(String method,
      [Map<String, dynamic>? args]) async {
    try {
      final raw = await _ch.invokeMethod<String>(method, args);
      final decoded = jsonDecode(raw ?? '{}');
      if (decoded is Map) {
        return WatchMouseStatus.fromMap(Map<String, dynamic>.from(decoded));
      }
      return WatchMouseStatus.error('返回格式异常');
    } catch (e) {
      return WatchMouseStatus.error('$e');
    }
  }

  /// 启动：开 HTTP 服务并显示光标
  static Future<WatchMouseStatus> start() => _call('watchMouseStart');

  /// 停止：关 HTTP 服务并移除光标
  static Future<WatchMouseStatus> stop() => _call('watchMouseStop');

  static Future<WatchMouseStatus> status() => _call('watchMouseStatus');

  /// 调整光标大小（dp）与移动灵敏度（倍率）
  static Future<WatchMouseStatus> config({
    double? sizeDp,
    double? speed,
  }) =>
      _call('watchMouseConfig', {'size_dp': sizeDp, 'speed': speed});

  /// 让已连接的小米手环直接打开「腕上鼠标」快应用（小米手环 9 Pro / Vela）
  static Future<Map<String, dynamic>> openOnBand() async {
    try {
      final raw = await _ch.invokeMethod<String>('watchBandOpen');
      final d = jsonDecode(raw ?? '{}');
      if (d is Map) return Map<String, dynamic>.from(d);
      return {'ok': false, 'error': '返回格式异常'};
    } catch (e) {
      return {'ok': false, 'error': '$e'};
    }
  }
}