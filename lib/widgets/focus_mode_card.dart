import 'dart:async';

import 'package:flutter/material.dart';

import '../focus_mode_bridge.dart';
import '../store.dart';

const bool _showHyperIslandQaButton =
    bool.fromEnvironment('HYPERISLAND_QA', defaultValue: false);

class FocusModeCard extends StatefulWidget {
  final AppStore store;
  const FocusModeCard({super.key, required this.store});

  @override
  State<FocusModeCard> createState() => _FocusModeCardState();
}

class _FocusModeCardState extends State<FocusModeCard>
    with WidgetsBindingObserver {
  bool _busy = false;
  bool _running = false;
  bool _paused = false;
  bool _refreshing = false;
  Timer? _timer;
  String _status = '专注模式已关闭';
  String _islandStatus = '正在检测小米超级岛…';
  bool _needsNotificationPermission = false;

  bool get _hasModel {
    final channel = widget.store.currentChannel;
    return channel != null && channel.apiKey.trim().isNotEmpty;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _activate();
  }

  void _activate() {
    _timer?.cancel();
    _refreshStatus();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (!_busy) _refreshStatus(quick: true);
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

  Future<void> _refreshStatus({bool quick = false}) async {
    if (_refreshing || _busy) return;
    _refreshing = true;
    try {
      final running = await FocusModeBridge.isRunning();
      final paused = running && await FocusModeBridge.isPaused();
      final delivery = running && !paused ? await FocusModeBridge.deliveryStatus() : '';
      if (!mounted || _busy) return;
      final status = !running
          ? (_hasModel ? '专注模式已关闭' : '先配置一个模型渠道和 API Key')
          : paused ? '已暂停识别，可从手机或手环继续'
          : delivery.isNotEmpty ? delivery : '正在识别，回答将发到手环';
      if (quick) {
        if (running != _running || paused != _paused || status != _status) {
          setState(() { _running = running; _paused = paused; _status = status; });
        }
        return;
      }
      final island = await FocusModeBridge.getIslandStatus();
      final protocol = island['protocolVersion'] as int? ?? 0;
      final supported = island['islandSupported'] == true;
      final focusPermission = island['focusPermission'] == true;
      final notificationsEnabled = island['notificationsEnabled'] == true;
      final runtimePermission = island['runtimePermissionGranted'] == true;
      if (!mounted) return;
      setState(() {
        _running = running;
        _needsNotificationPermission =
            !notificationsEnabled || !runtimePermission;
        _islandStatus = !supported
            ? protocol > 0
                ? '超级岛：系统支持焦点通知协议 $protocol，当前协议不支持岛形态'
                : '超级岛：系统未报告支持'
            : !notificationsEnabled || !runtimePermission
                ? '超级岛：设备支持，请先允许 Lumo 的通知权限'
                : !focusPermission
                    ? '超级岛：设备支持，但 Lumo 尚未获得焦点通知权限'
                    : '超级岛：已就绪，专注模式运行状态会显示在岛上';
        _paused = paused;
        _status = status;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _running = false;
        _islandStatus = '超级岛状态暂不可读';
        _status = '当前设备暂不支持屏幕读取';
      });
    } finally { _refreshing = false; }
  }

  Future<void> _pauseOrResume() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await FocusModeBridge.setPaused(!_paused);
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('操作失败，请刷新专注状态')));
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        await _refreshStatus(quick: true);
      }
    }
  }

  Future<void> _prepareNotifications() async {
    try {
      await FocusModeBridge.requestNotificationPermission();
    } catch (_) {}
    await _refreshStatus();
  }

  Future<void> _sendIslandTest() async {
    try {
      await FocusModeBridge.sendIslandTest();
      if (!mounted) return;
      setState(() {
        _islandStatus = '测试通知已发出，观察屏幕顶部 60 秒；若只出现在通知栏，检查焦点通知权限';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _islandStatus = '测试通知未发出，请检查应用通知权限';
      });
    }
  }

  Future<void> _setRunning(bool enabled) async {
    if (_busy) return;
    if (enabled && !widget.store.watchAutoSync) {
      setState(() => _status = '请先打开下方的手环消息同步');
      return;
    }
    if (enabled && !_hasModel) {
      setState(() => _status = '先配置一个模型渠道和 API Key');
      return;
    }

    setState(() {
      _busy = true;
      _status = enabled ? '等待系统屏幕共享授权…' : '正在停止专注模式…';
    });
    try {
      if (!enabled) {
        await FocusModeBridge.stop();
        if (!mounted) return;
        setState(() {
          _running = false;
          _status = '专注模式已关闭';
        });
        return;
      }

      final accepted = await FocusModeBridge.start();
      if (!accepted) {
        if (!mounted) return;
        setState(() {
          _running = false;
          _status = '系统屏幕共享授权已取消';
        });
        return;
      }

      var running = false;
      for (var attempt = 0; attempt < 8 && !running; attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        running = await FocusModeBridge.isRunning();
      }
      final paused = running && await FocusModeBridge.isPaused();
      final info = await FocusModeBridge.deliveryStatus();
      if (!mounted) return;
      setState(() {
        _running = running;
        _paused = paused;
        _status = running
            ? paused ? '已暂停识别，可从手机或手环继续'
                : info.isNotEmpty ? info : '正在识别，回答将发到手环'
            : info.isNotEmpty ? info : '未能启动屏幕读取，请重新开启';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _running = false;
        _status = '未能启动专注模式，请检查系统授权和模型渠道';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final canStart = _hasModel || _running;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 13),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.center_focus_strong_outlined,
                    color: scheme.onSurface, size: 20),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text('专注模式',
                      style: TextStyle(
                          fontSize: 13.5, fontWeight: FontWeight.w600)),
                ),
                if (_running && !_busy)
                  TextButton(onPressed: _pauseOrResume, child: Text(_paused ? '继续识别' : '暂停识别')),
                if (_busy)
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  Switch(
                    value: _running,
                    onChanged: canStart ? _setRunning : null,
                  ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(left: 28, right: 4),
              child: Text(
                _status,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.4,
                  color: _running ? scheme.onSurface : scheme.onSurfaceVariant,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(left: 28, right: 4, top: 5),
              child: Text(
                _islandStatus,
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.4,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            if (_showHyperIslandQaButton)
              Padding(
                padding: const EdgeInsets.only(left: 24, top: 2),
                child: TextButton(
                  onPressed: _sendIslandTest,
                  child: const Text('发送 60 秒灵动岛测试'),
                ),
              ),
            if (_needsNotificationPermission)
              Padding(
                padding: const EdgeInsets.only(left: 24, top: 2),
                child: TextButton(
                  onPressed: () async {
                    await _prepareNotifications();
                    if (!_needsNotificationPermission) return;
                    try {
                      await FocusModeBridge.openNotificationSettings();
                    } catch (_) {}
                  },
                  child: const Text('打开通知设置'),
                ),
              ),
            const SizedBox(height: 7),
            Padding(
              padding: const EdgeInsets.only(left: 28, right: 4),
              child: Text(
                '手环连接后，应用将识别到的问题发给当前模型，回答经 AstroBox 发送。断开手环或关闭消息同步后暂停识别，系统屏幕共享仍会保持，直至关闭专注模式。',
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.45,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(height: 4),
            Padding(
              padding: const EdgeInsets.only(left: 28, right: 4),
              child: Text(
                '每次开启都需系统屏幕共享授权（若系统提供范围选择，请选“整个屏幕”）；系统会显示媒体投影状态提示，位置取决于通知授权和厂商设置。可在本页关闭。',
                style: TextStyle(
                  fontSize: 11,
                  height: 1.4,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
