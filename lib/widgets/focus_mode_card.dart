import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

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
  bool _probing = false;
  String _captureMode = '';
  String _preferredMode = 'accessibility';
  Timer? _timer;
  String _status = '专注模式已关闭';
  String _budget = '';
  String _islandStatus = '正在检测小米超级岛…';
  bool _needsNotificationPermission = false;

  bool get _hasModel {
    final channel = widget.store.currentChannel;
    return channel != null && channel.apiKey.trim().isNotEmpty;
  }

  @override
  void initState() {
    super.initState();
    _preferredMode = widget.store.focusCaptureMode;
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
      final delivery = running ? await FocusModeBridge.deliveryStatus() : '';
      final resource = running
          ? await FocusModeBridge.resourceStatus()
          : const <String, dynamic>{};
      final ms = resource['intervalMs'] as int? ?? 0;
      final reason = resource['reason'] as String? ?? '';
      final budget = paused
          ? '暂停期间不采集屏幕'
          : ms <= 0
              ? ''
              : '${resource['mode'] == 'saving' ? '节能' : '标准'}模式 · 最短采样间隔 ${(ms / 1000).toStringAsFixed(1)} 秒${reason.isEmpty ? '' : ' · $reason'}';
      final mode = running ? await FocusModeBridge.captureMode() : '';
      if (!mounted || _busy) return;
      final status = !running
          ? (_hasModel ? '专注模式已关闭' : '先配置一个模型渠道和 API Key')
          : delivery.isNotEmpty
              ? delivery
              : paused
                  ? '已暂停识别，可从手机或手环继续'
                  : mode == 'accessibility'
                      ? '免投屏识别中，回答将发到手环'
                      : '正在识别，回答将发到手环';
      if (quick) {
        if (running != _running ||
            paused != _paused ||
            status != _status ||
            budget != _budget ||
            mode != _captureMode) {
          setState(() {
            _running = running;
            _paused = paused;
            _status = status;
            _budget = budget;
            _captureMode = mode;
          });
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
                    : '超级岛已获得通知权限，实际显示由系统决定';
        _paused = paused;
        _status = status;
        _budget = budget;
        _captureMode = mode;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _running = false;
        _islandStatus = '超级岛状态暂不可读';
        _status = '当前设备暂不支持屏幕读取';
      });
    } finally {
      _refreshing = false;
    }
  }

  void _selectCaptureMode(String mode) {
    if (_busy || _running) return;
    if (_preferredMode == mode) return;
    widget.store.setFocusCaptureMode(mode);
    setState(() => _preferredMode = mode);
  }

  void _toggleBlockOverlays(bool v) {
    widget.store.setFocusBlockOverlays(v);
    setState(() {});
  }

  Future<void> _pauseOrResume() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await FocusModeBridge.setPaused(!_paused);
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('操作失败，请刷新专注状态')));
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

  Future<void> _runProbe() async {
    if (_probing) return;
    setState(() => _probing = true);
    Map<String, dynamic> res;
    try {
      res = await FocusModeBridge.probeAccessibilityRead();
    } catch (e) {
      res = <String, dynamic>{'ok': false, 'error': '调用失败：$e'};
    }
    if (!mounted) return;
    setState(() => _probing = false);
    final ok = res['ok'] == true;
    final text = (res['text'] ?? '').toString();
    final body = ok
        ? '通道：无障碍截图（免投屏）\n耗时：${res['ms']}ms\n尺寸：${res['width']}×${res['height']}\n识别到 ${res['chars']} 字：\n${text.isEmpty ? '（未识别到文字）' : text}'
        : '失败：${res['error'] ?? '未知错误'}';
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ok ? '免投屏读屏正常' : '免投屏读屏失败'),
        content: SingleChildScrollView(child: SelectableText(body)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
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
      _status = enabled ? '正在启动屏幕读取…' : '正在停止专注模式…';
    });
    try {
      if (!enabled) {
        await FocusModeBridge.stop();
        if (!mounted) return;
        setState(() {
          _running = false;
          _captureMode = '';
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
      final mode = running ? await FocusModeBridge.captureMode() : '';
      if (!mounted) return;
      setState(() {
        _running = running;
        _paused = paused;
        _captureMode = mode;
        _status = running
            ? info.isNotEmpty
                ? info
                : paused
                    ? '已暂停识别，可从手机或手环继续'
                    : mode == 'accessibility'
                        ? '免投屏识别中，回答将发到手环'
                        : '正在识别，回答将发到手环'
            : info.isNotEmpty
                ? info
                : '未能启动屏幕读取，请重新开启';
      });
    } catch (e) {
      if (!mounted) return;
      final msg = e is PlatformException && (e.message ?? '').isNotEmpty
          ? e.message!
          : '未能启动专注模式，请检查系统授权和模型渠道';
      setState(() {
        _running = false;
        _status = msg;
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
                  TextButton(
                      onPressed: _pauseOrResume,
                      child: Text(_paused ? '继续识别' : '暂停识别')),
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
            if (_running && _budget.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 28, right: 4, top: 5),
                child:
                    Text(_budget, style: Theme.of(context).textTheme.bodySmall),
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
            Padding(
              padding: const EdgeInsets.only(left: 24, top: 6, right: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '读屏方式',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 6),
                  SizedBox(
                    width: double.infinity,
                    child: SegmentedButton<String>(
                      segments: const [
                        ButtonSegment<String>(
                          value: 'accessibility',
                          label: Text('无障碍截图'),
                          icon: Icon(Icons.accessibility_new, size: 16),
                        ),
                        ButtonSegment<String>(
                          value: 'projection',
                          label: Text('系统屏幕共享'),
                          icon: Icon(Icons.cast_connected, size: 16),
                        ),
                      ],
                      selected: <String>{_preferredMode},
                      onSelectionChanged: (_running || _busy)
                          ? null
                          : (selection) => _selectCaptureMode(selection.first),
                      showSelectedIcon: false,
                      style: const ButtonStyle(
                        visualDensity: VisualDensity.compact,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _preferredMode == 'accessibility'
                        ? '无障碍截图：免投屏、不弹系统授权，需开启 Lumo 无障碍服务（Android 11+）。'
                        : '系统屏幕共享：开启时会弹系统授权框并显示投屏/录屏状态图标，不依赖无障碍服务。',
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.4,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  if (_running || _busy)
                    Text(
                      '关闭专注模式后可切换读屏方式',
                      style: TextStyle(
                        fontSize: 11,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(left: 24, top: 2, right: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '专注时禁用悬浮窗',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurface,
                          ),
                        ),
                        Text(
                          '运行期间隐藏 Lumo 的悬浮光标等悬浮窗，关闭专注模式后恢复',
                          style: TextStyle(
                            fontSize: 11,
                            height: 1.35,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Switch(
                    value: widget.store.focusBlockOverlays,
                    onChanged: _toggleBlockOverlays,
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(left: 24, top: 2),
              child: TextButton(
                onPressed: _probing ? null : _runProbe,
                child: Text(_probing ? '正在读取屏幕…' : '免投屏读屏自检'),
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
                '手环连接后，应用将识别到的问题发给当前模型，回答经 AstroBox 发送。断开手环或关闭消息同步后暂停识别，屏幕读取会保持，直至关闭专注模式。',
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
                (_running
                        ? _captureMode == 'accessibility'
                        : _preferredMode == 'accessibility')
                    ? '当前选择「无障碍截图」：不弹屏幕共享授权，也不显示投屏状态图标，需保持 Lumo 无障碍开启；关闭专注模式后可切换为「系统屏幕共享」。'
                    : '当前选择「系统屏幕共享」：开启时会弹出系统授权框（若系统提供范围选择，请选“整个屏幕”），并会显示投屏/录屏状态图标；关闭专注模式后可切换读屏方式。',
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
