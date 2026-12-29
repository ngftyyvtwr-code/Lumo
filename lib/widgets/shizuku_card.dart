import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../phone_control.dart';
import '../shizuku_bridge.dart';

/// 深层权限（Shizuku 式 / 无线调试）：给 Lumo 授权 shell（uid 2000）级能力。
class ShizukuCard extends StatefulWidget {
  const ShizukuCard({super.key});

  @override
  State<ShizukuCard> createState() => _ShizukuCardState();
}

class _ShizukuCardState extends State<ShizukuCard>
    with WidgetsBindingObserver {
  bool _installed = false;
  bool _running = false;
  bool _authorized = false;
  bool _wireless = false;
  int _uid = -1;
  bool _busy = false;
  bool _refreshing = false;
  String _selfTest = '';
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _activate();
  }

  void _activate() {
    _timer?.cancel();
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (!_busy) _refresh();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _activate();
    } else {
      _timer?.cancel();
    }
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      final s = await ShizukuBridge.status();
      if (!mounted || s.isEmpty) return;
      final installed = s['installed'] == true;
      final running = s['running'] == true;
      final authorized = s['authorized'] == true;
      final wireless = s['wirelessEnabled'] == true;
      final uid = (s['uid'] as num?)?.toInt() ?? -1;
      if (installed != _installed ||
          running != _running ||
          authorized != _authorized ||
          wireless != _wireless ||
          uid != _uid) {
        setState(() {
          _installed = installed;
          _running = running;
          _authorized = authorized;
          _wireless = wireless;
          _uid = uid;
        });
      }
    } finally {
      _refreshing = false;
    }
  }

  String get _statusText {
    if (!_installed) {
      return '未检测到 Shizuku：先点「下载 Shizuku」安装，再用系统无线调试配对启动';
    }
    if (!_running) {
      return 'Shizuku 已安装但服务未运行：打开 Shizuku，通过无线调试配对码启动服务';
    }
    if (!_authorized) {
      return 'Shizuku 服务运行中，尚未授权：点「授权 Lumo」并在弹窗中允许';
    }
    return '已授权：shell 级权限（${_uid >= 0 ? 'uid $_uid' : 'uid 2000'}）';
  }

  Future<void> _runAction(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        await _refresh();
      }
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _openWireless() async {
    await _runAction(() async {
      final result = await ShizukuBridge.openWirelessDebugging();
      if (result == 'development') {
        _toast('已打开开发者选项：请下滑找到「无线调试」并打开');
      } else if (result != 'wireless') {
        _toast('未能打开系统无线调试页，请手动到 开发者选项 → 无线调试');
      }
    });
  }

  Future<void> _openShizuku() async {
    await _runAction(() async {
      final ok = await ShizukuBridge.openShizuku();
      if (!ok) _toast('未能打开 Shizuku，请手动在浏览器搜索 Shizuku 官方下载');
    });
  }

  Future<void> _requestPermission() async {
    await _runAction(() async {
      final granted = await ShizukuBridge.requestPermission();
      _toast(granted ? '已获得深层权限（shell 级）' : '未授权：请在 Shizuku 弹窗中允许 Lumo');
    });
  }

  Future<void> _runSelfTest() async {
    await _runAction(() async {
      final r = await ShizukuBridge.selfTest();
      if (r['ok'] == true) {
        final uid = (r['uid'] ?? '').toString();
        final w = r['width'] ?? 0;
        final h = r['height'] ?? 0;
        final bytes = (r['bytes'] as num?)?.toInt() ?? 0;
        final ms = r['ms'] ?? 0;
        final text =
            '深权自检通过：$uid · 截屏 ${w}×$h · ${(bytes / 1024).toStringAsFixed(0)}KB · ${ms}ms';
        if (mounted) setState(() => _selfTest = text);
        _toast(text);
      } else {
        final err = (r['error'] ?? '未知错误').toString();
        if (mounted) setState(() => _selfTest = '深权自检失败：$err');
        _toast('深权自检失败：$err');
      }
    });
  }

  /// 纯画面采集自检：无障碍关闭时，shot 自动走 Shizuku(shell) 的 screencap。
  Future<void> _runShotTest() async {
    await _runAction(() async {
      final raw = await PhoneControl.call('shot');
      Map<String, dynamic> m = {};
      try {
        final j = jsonDecode(raw);
        if (j is Map) m = Map<String, dynamic>.from(j);
      } catch (_) {}
      if (m['ok'] == true) {
        final w = m['w'] ?? 0;
        final h = m['h'] ?? 0;
        final bytes = (m['bytes'] as num?)?.toInt() ?? 0;
        final via = (m['via'] ?? '').toString();
        final text =
            '纯画面采集通过${via.isEmpty ? '' : '（$via）'}：${w}×$h · ${(bytes / 1024).toStringAsFixed(0)}KB · 无需开启无障碍';
        if (mounted) setState(() => _selfTest = text);
        _toast(text);
      } else {
        final err = (m['error'] ?? raw).toString();
        if (mounted) setState(() => _selfTest = '纯画面采集失败：$err');
        _toast('纯画面采集失败：$err');
      }
    });
  }

  Future<void> _enableAccessibility() async {
    await _runAction(() async {
      final r = await ShizukuBridge.enableAccessibility();
      if (r['ok'] == true) {
        _toast((r['message'] ?? '已通过深层权限开启 Lumo 无障碍').toString());
      } else {
        _toast('开启失败：${r['error'] ?? '未知错误'}');
      }
    });
  }

  Widget _btn({
    required Widget child,
    required VoidCallback? onPressed,
    IconData? icon,
  }) {
    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        minimumSize: const Size(0, 32),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      child: icon == null
          ? child
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 15),
                const SizedBox(width: 4),
                child,
              ],
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 13),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.terminal_rounded,
                    color: scheme.onSurface, size: 20),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text('深层权限（Shizuku 式）',
                      style: TextStyle(
                          fontSize: 13.5, fontWeight: FontWeight.w600)),
                ),
                if (_busy)
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  IconButton(
                    onPressed: _refresh,
                    tooltip: '刷新状态',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                  ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(left: 28, right: 4),
              child: Text(
                _statusText,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.4,
                  color: _authorized ? scheme.onSurface : scheme.onSurfaceVariant,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(left: 28, right: 4, top: 3),
              child: Text(
                '系统无线调试：${_wireless ? '已开启' : '未开启'}',
                style: TextStyle(
                    fontSize: 11.5, height: 1.4, color: scheme.onSurfaceVariant),
              ),
            ),
            if (_selfTest.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 28, right: 4, top: 5),
                child: Text(
                  _selfTest,
                  style: TextStyle(
                      fontSize: 11.5,
                      height: 1.4,
                      color: scheme.primary,
                      fontWeight: FontWeight.w500),
                ),
              ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.only(left: 20),
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  _btn(
                    icon: Icons.wifi_tethering_rounded,
                    child: const Text('系统无线调试', style: TextStyle(fontSize: 12)),
                    onPressed: _busy ? null : _openWireless,
                  ),
                  _btn(
                    icon: Icons.open_in_new_rounded,
                    child: Text(_installed ? '打开 Shizuku' : '下载 Shizuku',
                        style: const TextStyle(fontSize: 12)),
                    onPressed: _busy ? null : _openShizuku,
                  ),
                  if (_running && !_authorized)
                    FilledButton(
                      onPressed: _busy ? null : _requestPermission,
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 4),
                        minimumSize: const Size(0, 32),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text('授权 Lumo', style: TextStyle(fontSize: 12)),
                    ),
                  if (_authorized)
                    _btn(
                      icon: Icons.verified_outlined,
                      child: const Text('深层权限自检', style: TextStyle(fontSize: 12)),
                      onPressed: _busy ? null : _runSelfTest,
                    ),
                  if (_authorized)
                    _btn(
                      icon: Icons.screenshot_monitor_rounded,
                      child: const Text('纯画面采集自检', style: TextStyle(fontSize: 12)),
                      onPressed: _busy ? null : _runShotTest,
                    ),
                  if (_authorized)
                    _btn(
                      icon: Icons.accessibility_new_rounded,
                      child: const Text('深权开启无障碍', style: TextStyle(fontSize: 12)),
                      onPressed: _busy ? null : _enableAccessibility,
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(left: 28, right: 4, top: 8),
              child: Text(
                '用法：开发者选项打开「无线调试」→ 打开 Shizuku 并用 6 位配对码启动服务 → 回到这里点「授权 Lumo」。授权后 Lumo 可用 shell 级能力：系统截屏（screencap，不依赖无障碍）、模拟输入（input tap）、修改系统设置（如一键开启 Lumo 无障碍）。',
                style: TextStyle(
                    fontSize: 11.5, height: 1.45, color: scheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ),
    );
  }
}