import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'phone_control.dart';

/// 安装后 / 启动时全量权限自动索要引导：
/// - 一次系统批量弹窗申请通知 + 相册运行时权限；
/// - 悬浮窗权限跳设置，开启或返回后自动进入下一项；
/// - 电池优化白名单弹系统「允许后台运行」框；
/// - 无障碍服务跳设置，开启或返回后自动结束汇总。
/// 全流程挂起式 await 驱动，不依赖重复生命周期弹窗，避免来回切换 App 时反复弹窗骚扰。
class PermissionGuide {
  PermissionGuide._();

  static bool _running = false;
  static bool get isRunning => _running;

  /// 检查并按需引导用户开启全部权限。
  /// [fromLaunch] = true 表示启动自动检查（先弹确认窗，用户点「一键全部开启」后连续执行）；
  /// [fromLaunch] = false 表示用户在设置页手动点「一键授权全部权限」（直接开始连续执行）。
  static Future<SystemPermStatus> run(
    BuildContext context, {
    required bool fromLaunch,
  }) async {
    if (_running) return PhoneControl.permissionStatus();
    _running = true;
    try {
      var st = await PhoneControl.permissionStatus();
      if (!context.mounted || !st.supported) return st;
      if (st.allGranted) {
        if (!fromLaunch) _toast(context, '全部系统权限已就绪，可以正常操作手机了');
        return st;
      }

      if (fromLaunch) {
        final go = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (_) => PermissionGuideDialog(initial: st),
        );
        if (go != true || !context.mounted) return st;
      }

      st = await _runSequence(context, st);
      return st;
    } finally {
      _running = false;
    }
  }

  static Future<SystemPermStatus> _runSequence(
    BuildContext context,
    SystemPermStatus initial,
  ) async {
    var st = initial;
    // 最多两轮：若第一轮完全无进展（用户拒绝了某项），第二轮直接跳过该项强跳，避免死循环拉设置页
    for (var pass = 0; pass < 2; pass++) {
      var progressed = false;

      // 1) 运行时权限：通知 + 相册一次批量弹系统授权框
      if ((!st.notifications || !st.photos) && (pass == 0 || !st.accessibility)) {
        if (!context.mounted) return st;
        _toast(context, '第 1 步/共 4 步：请在系统弹窗里允许「通知」和「照片/相册」权限');
        final before = '${st.notifications}_${st.photos}';
        st = await _withTimeout(
          PhoneControl.requestAllRuntimePermissions(),
          const Duration(seconds: 60),
        );
        if ('${st.notifications}_${st.photos}' != before) progressed = true;
      }

      // 2) 悬浮窗权限（兜底悬浮窗/审批浮层需要；跨 App 无障碍岛本身不依赖它，但一并开齐）
      if (!st.overlay && pass == 0) {
        if (!context.mounted) return st;
        _toast(
            context, '第 2 步/共 4 步：在「显示在其他应用上层」里允许Lumo，开启后按返回键自动继续');
        final was = st.overlay;
        st = await _withTimeout(
          PhoneControl.requestOverlayPermissionAwait(),
          const Duration(seconds: 60),
        );
        if (st.overlay != was) progressed = true;
      }

      // 3) 电池优化白名单（允许后台运行，防任务切后台被杀）
      if (!st.battery) {
        if (!context.mounted) return st;
        _toast(context, '第 3 步/共 4 步：在系统弹窗里点「允许」后台运行（防止切后台任务被系统杀掉）');
        final was = st.battery;
        st = await _withTimeout(
          PhoneControl.requestBatteryOptimization(),
          const Duration(seconds: 45),
        );
        if (st.battery != was) progressed = true;
      }

      // 4) 无障碍服务（屏幕操作核心）
      if (!st.accessibility) {
        if (!context.mounted) return st;
        _toast(context,
            '第 4 步/共 4 步：在无障碍列表找到「Lumo」打开开关（若提示受限设置，请先到应用详情右上角⋮选「允许受限设置」），完成后按返回键');
        final was = st.accessibility;
        st = await _withTimeout(
          PhoneControl.openAccessibilitySettingsAwait(),
          const Duration(seconds: 90),
        );
        if (st.accessibility != was) progressed = true;
      }

      if (st.allGranted || !progressed) break;
    }

    st = await PhoneControl.permissionStatus();
    if (!context.mounted) return st;
    if (st.allGranted) {
      _toast(context, '✓ 全部系统权限已开启，可以正常帮你操作手机了');
      return st;
    }

    final missing = <String>[
      if (!st.accessibility) '无障碍（屏幕操作）',
      if (!st.overlay) '悬浮窗',
      if (!st.battery) '后台运行（电池白名单）',
      if (!st.notifications) '通知',
      if (!st.photos) '相册图片',
    ];
    final retry = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('部分权限还未开启'),
        content: Text(
          '还未开启：${missing.join('、')}。\n\n'
          '如果无障碍提示「受限设置」无法开启，或权限弹窗点到了拒绝，可点「去应用详情页」，在系统页面手动开启（受限设置：右上角 ⋮ → 允许受限设置）。',
          style: const TextStyle(fontSize: 13, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('稍后再说'),
          ),
          FilledButton.tonal(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('去应用详情页'),
          ),
        ],
      ),
    );
    if (retry == true && context.mounted) {
      _toast(context, '请在应用详情页开启缺失权限，完成后按返回键回到Lumo');
      await PhoneControl.openAppDetailsSettings();
      if (context.mounted) {
        final after = await PhoneControl.permissionStatus();
        if (after.allGranted) {
          _toast(context, '✓ 全部系统权限已开启');
          return after;
        }
        return after;
      }
    }
    return st;
  }

  static Future<SystemPermStatus> _withTimeout(
    Future<SystemPermStatus> future,
    Duration timeout,
  ) async {
    try {
      return await future.timeout(timeout);
    } on TimeoutException {
      return PhoneControl.permissionStatus();
    } catch (_) {
      return PhoneControl.permissionStatus();
    }
  }

  static void _toast(BuildContext context, String text) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(text),
        duration: const Duration(seconds: 6),
      ));
  }
}

class PermissionGuideDialog extends StatefulWidget {
  final SystemPermStatus initial;
  const PermissionGuideDialog({super.key, required this.initial});

  @override
  State<PermissionGuideDialog> createState() => _PermissionGuideDialogState();
}

class _PermissionGuideDialogState extends State<PermissionGuideDialog> {
  late SystemPermStatus _st = widget.initial;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) async {
      final s = await PhoneControl.permissionStatus();
      if (mounted && s.supported) setState(() => _st = s);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    const okColor = Color(0xFF2E9E6B);

    Widget row(IconData icon, String title, String desc, bool ok) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 20, color: ok ? okColor : scheme.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: const TextStyle(
                          fontSize: 13, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 1),
                  Text(
                    ok ? '已开启' : desc,
                    style: TextStyle(
                      fontSize: 11,
                      height: 1.35,
                      color: ok ? okColor : scheme.onSurfaceVariant,
                      fontWeight: ok ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ],
              ),
            ),
            Icon(ok ? Icons.check_circle : Icons.radio_button_unchecked,
                size: 17, color: ok ? okColor : scheme.outline),
          ],
        ),
      );
    }

    return AlertDialog(
      title: const Text('开启全部系统权限'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '为了帮你持续、稳定地自动操作手机，需要一次性开齐以下权限。点「一键全部开启」后会按顺序自动弹出系统授权与设置页，跟着点「允许」、完成后按返回键即可自动进入下一项。',
              style: TextStyle(
                  fontSize: 12, height: 1.45, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 12),
            row(Icons.accessibility_new_rounded, '屏幕操作（无障碍服务）',
                '用于读屏、点击、滑动、输入', _st.accessibility),
            row(Icons.layers_outlined, '悬浮窗（显示在其他应用上层）',
                '用于兜底悬浮控制与审批浮层', _st.overlay),
            row(Icons.battery_charging_full_rounded, '后台运行（电池优化白名单）',
                '防止切到其他 App 执行任务时被系统杀掉', _st.battery),
            row(Icons.notifications_active_outlined, '发送通知',
                '任务完成或需要确认时通知你', _st.notifications),
            row(Icons.photo_library_outlined, '读取相册图片',
                '从相册选择图片发给助手', _st.photos),
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('暂不')),
        FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('一键全部开启')),
      ],
    );
  }
}
