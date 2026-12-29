import 'package:material_ui/material_ui.dart';

import '../models.dart';
import '../permission_policy.dart';
import '../phone_control.dart';
import '../store.dart';
import 'settings_page.dart';

/// 底部弹层外壳（DSH Go 风格的圆角上滑弹层：顶部拖条 + 标题 + 卡片内容）
class _SheetShell extends StatelessWidget {
  final String title;
  final Widget child;

  const _SheetShell({required this.title, required this.child});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text(
                  title,
                  style: const TextStyle(
                      fontSize: 19, fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(height: 12),
              Flexible(child: SingleChildScrollView(child: child)),
            ],
          ),
        ),
      ),
    );
  }
}

Widget _sheetCard(BuildContext context, List<Widget> rows) {
  final scheme = Theme.of(context).colorScheme;
  final out = <Widget>[];
  for (var i = 0; i < rows.length; i++) {
    if (i > 0) {
      out.add(Divider(
        height: 1,
        indent: 58,
        endIndent: 12,
        color: scheme.outlineVariant.withValues(alpha: 0.35),
      ));
    }
    out.add(rows[i]);
  }
  return Container(
    decoration: BoxDecoration(
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.35)),
    ),
    child: Column(children: out),
  );
}

Widget _optionRow({
  required BuildContext context,
  required IconData icon,
  required String title,
  required String desc,
  required bool selected,
  required VoidCallback onTap,
  bool showDefaultTag = false,
  String? statusText,
}) {
  final scheme = Theme.of(context).colorScheme;
  return InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(14),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(14, 13, 12, 13),
      child: Row(
        children: [
          Icon(icon, size: 22, color: scheme.onSurfaceVariant),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: const TextStyle(
                        fontSize: 15, fontWeight: FontWeight.w600)),
                if (desc.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(desc,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.4,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.9),
                      )),
                ],
              ],
            ),
          ),
          if (statusText != null) ...[
            const SizedBox(width: 8),
            Text(statusText,
                style:
                    TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant)),
          ],
          if (showDefaultTag) ...[
            const SizedBox(width: 8),
            Text('默认',
                style:
                    TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant)),
          ],
          if (selected) ...[
            const SizedBox(width: 6),
            Icon(Icons.check_rounded, size: 20, color: scheme.primary),
          ],
        ],
      ),
    ),
  );
}

// ---------------------------------------------------------------------------
// 弹层 1：「这次对话的权限」
// ---------------------------------------------------------------------------

const Map<String, IconData> permIcons = <String, IconData>{
  permReadonly: Icons.visibility_outlined,
  permWorkspace: Icons.shield_outlined,
  permFull: Icons.gpp_maybe_outlined,
};

/// 打开「这次对话的权限」弹层。返回 true 表示用户改过档位。
Future<bool> showConversationPermissionSheet(
  BuildContext context,
  AppStore store,
  ChatSession session,
) async {
  final changed = await showModalBottomSheet<bool>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (ctx) {
      final effective = store.effectivePermissionMode(session);
      return _SheetShell(
        title: '这次对话的权限',
        child: _sheetCard(ctx, [
          for (final m in permModes)
            _optionRow(
              context: ctx,
              icon: permIcons[m]!,
              title: permTitle(m),
              desc: permDesc(m),
              selected: m == effective,
              showDefaultTag: m == store.permissionMode,
              onTap: () {
                // 选回「新对话默认」那一档时不固化为会话覆盖，继续跟随默认
                store.setSessionPermissionMode(
                    session, m == store.permissionMode ? '' : m);
                Navigator.of(ctx).pop(true);
              },
            ),
        ]),
      );
    },
  );
  return changed == true;
}

// ---------------------------------------------------------------------------
// 弹层 2：「这次对话的预设」
// ---------------------------------------------------------------------------

const Map<String, IconData> presetIcons = <String, IconData>{
  presetStandard: Icons.build_outlined,
  presetChat: Icons.tune_rounded,
  presetPtc: Icons.filter_none_rounded,
  presetMinimal: Icons.crop_square_rounded,
  presetCreative: Icons.auto_fix_high_outlined,
  presetCompanion: Icons.favorite_border_rounded,
};

/// 打开「这次对话的预设」弹层。返回 true 表示用户改过预设。
Future<bool> showConversationPresetSheet(
  BuildContext context,
  AppStore store,
  ChatSession session,
) async {
  final changed = await showModalBottomSheet<bool>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (ctx) {
      return _SheetShell(
        title: '这次对话的预设',
        child: _sheetCard(ctx, [
          for (final p in chatPresets)
            _optionRow(
              context: ctx,
              icon: presetIcons[p.id] ?? Icons.tune_rounded,
              title: p.title,
              desc: p.desc,
              selected: session.preset == p.id,
              showDefaultTag: p.id == presetStandard,
              onTap: () {
                store.setSessionPreset(session, p.id);
                Navigator.of(ctx).pop(true);
              },
            ),
        ]),
      );
    },
  );
  return changed == true;
}

// ---------------------------------------------------------------------------
// 弹层 3：「选择 Agent」（Lumo 里 = 选择执行对话的模型渠道 / 外脑）
// ---------------------------------------------------------------------------

/// 打开「选择 Agent」弹层。返回 true 表示切换过渠道或去了管理页。
Future<bool> showAgentSheet(
  BuildContext context,
  AppStore store,
) async {
  final res = await showModalBottomSheet<String>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (ctx) {
      final cur = store.currentChannel;
      final scheme = Theme.of(ctx).colorScheme;
      return _SheetShell(
        title: '选择 Agent',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _sheetCard(ctx, [
              if (store.channels.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    '还没有配置 Agent（模型渠道）。点下面「管理 Agent」添加 DeepSeek 等渠道，或接入 WorkBuddy 界面驱动。',
                    style: TextStyle(
                        fontSize: 12.5, color: scheme.onSurfaceVariant),
                  ),
                ),
              for (final c in store.channels)
                _optionRow(
                  context: ctx,
                  icon: c.isWorkBuddyUi
                      ? Icons.smart_toy_outlined
                      : Icons.auto_awesome_outlined,
                  title: c.name.isEmpty ? c.model : c.name,
                  desc: c.isWorkBuddyUi
                      ? 'WorkBuddy App 界面驱动（非 API）'
                      : (c.model.isEmpty ? 'API 渠道' : '${c.model} · API 渠道'),
                  selected: cur != null && cur.id == c.id,
                  statusText: cur != null && cur.id == c.id ? '当前' : null,
                  onTap: () {
                    store.selectChannel(c.id);
                    Navigator.of(ctx).pop('selected');
                  },
                ),
              InkWell(
                onTap: () => Navigator.of(ctx).pop('manage'),
                borderRadius: BorderRadius.circular(14),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 13, 12, 13),
                  child: Row(
                    children: [
                      Icon(Icons.tune_rounded,
                          size: 22, color: scheme.onSurfaceVariant),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('管理 Agent',
                                style: TextStyle(
                                    fontSize: 15, fontWeight: FontWeight.w600)),
                            SizedBox(height: 3),
                            Text('安装、登录、API Key 和默认设置',
                                style: TextStyle(fontSize: 12)),
                          ],
                        ),
                      ),
                      Icon(Icons.chevron_right_rounded,
                          color: scheme.onSurfaceVariant),
                    ],
                  ),
                ),
              ),
            ]),
            const SizedBox(height: 8),
          ],
        ),
      );
    },
  );
  if (res == 'manage' && context.mounted) {
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => SettingsPage(store: store),
    ));
    return true;
  }
  return res == 'selected';
}

// ---------------------------------------------------------------------------
// 「手机操控确认」弹层
// ---------------------------------------------------------------------------

Future<void> _showPhoneConfirmSheet(BuildContext context, AppStore store) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (ctx) {
      const icons = <String, IconData>{
        phoneConfirmAlways: Icons.flash_on_outlined,
        phoneConfirmSensitive: Icons.shield_outlined,
        phoneConfirmEvery: Icons.touch_app_outlined,
      };
      return _SheetShell(
        title: '手机操控确认',
        child: _sheetCard(ctx, [
          for (final v in phoneConfirmModes)
            InkWell(
              onTap: () {
                store.setPhoneConfirm(v);
                Navigator.of(ctx).pop();
              },
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 13, 12, 13),
                child: Row(
                  children: [
                    Icon(icons[v],
                        size: 22,
                        color: Theme.of(ctx).colorScheme.onSurfaceVariant),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(phoneConfirmTitle(v),
                              style: const TextStyle(
                                  fontSize: 15, fontWeight: FontWeight.w600)),
                          const SizedBox(height: 3),
                          Text(phoneConfirmDescs[v]!,
                              style: TextStyle(
                                  fontSize: 12,
                                  height: 1.4,
                                  color: Theme.of(ctx)
                                      .colorScheme
                                      .onSurfaceVariant)),
                        ],
                      ),
                    ),
                    if (store.phoneConfirm == v)
                      Icon(Icons.check_rounded,
                          size: 20, color: Theme.of(ctx).colorScheme.primary),
                  ],
                ),
              ),
            ),
        ]),
      );
    },
  );
}

// ---------------------------------------------------------------------------
// 权限设置页（「权限：执行命令、修改文件前，要不要先问你」）
// ---------------------------------------------------------------------------

class PermissionPage extends StatefulWidget {
  final AppStore store;
  const PermissionPage({super.key, required this.store});

  @override
  State<PermissionPage> createState() => _PermissionPageState();
}

class _PermissionPageState extends State<PermissionPage> {
  SystemPermStatus? _st;
  bool _busy = false;

  AppStore get store => widget.store;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final st = await PhoneControl.permissionStatus();
    if (!mounted) return;
    setState(() => _st = st);
    // 系统「所有文件访问权限」被用户手动关掉时，同步把开关置为关
    if (!st.allFiles && store.fileAccessEnabled) {
      store.setFileAccessEnabled(false);
    }
  }

  Future<void> _disableOwnAccessibility() async {
    if (_busy) return;
    final accepted = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
              title: const Text('关闭当前应用的无障碍服务？'),
              content: const Text(
                  '正在执行的手机操作将中断，使用无障碍读屏的专注模式会暂停。需要再次使用时，请在系统设置中手动开启。'),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('取消')),
                FilledButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('关闭服务')),
              ],
            ));
    if (!mounted || accepted != true) return;
    setState(() => _busy = true);
    try {
      final ok = await PhoneControl.disableOwnAccessibility();
      await _refresh();
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(ok ? '当前应用的无障碍服务已关闭' : '暂未确认关闭，请在系统无障碍设置中检查')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toggleFileAccess(bool v) async {
    if (_busy) return;
    if (!v) {
      store.setFileAccessEnabled(false);
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('已关闭「访问手机文件」开关（系统里的所有文件访问权限需在系统设置中手动关闭）')));
      return;
    }
    setState(() => _busy = true);
    final st = await PhoneControl.requestAllFilesAccessAwait();
    if (!mounted) return;
    setState(() {
      _st = st;
      _busy = false;
    });
    store.setFileAccessEnabled(st.allFiles);
    if (!st.allFiles) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('未获得「所有文件访问权限」：请在系统页里允许 Lumo 访问所有文件后再打开此开关')));
    }
  }

  Future<void> _selectDefaultMode(String m) async {
    if (m == permFull && store.permissionMode != permFull) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('切换为「完全权限」？'),
          content: const Text(
              '新对话默认不再逐次确认，工具调用（含手机屏幕操作）直接执行。\n\n支付、输入密码、删除数据等 L3 高危操作在任何权限档下都仍会强制确认。'),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('取消')),
            FilledButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: const Text('确定')),
          ],
        ),
      );
      if (ok != true) return;
    }
    store.setPermissionMode(m);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final st = _st;
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
          children: [
            Row(
              children: [
                IconButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  icon: const Icon(Icons.arrow_back_rounded),
                  style: IconButton.styleFrom(
                    backgroundColor:
                        scheme.surfaceContainerHighest.withValues(alpha: 0.6),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            const Padding(
              padding: EdgeInsets.only(left: 6),
              child: Text('权限',
                  style: TextStyle(fontSize: 30, fontWeight: FontWeight.w700)),
            ),
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: Text('执行命令、修改文件前，要不要先问你',
                  style: TextStyle(
                      fontSize: 13.5, color: scheme.onSurfaceVariant)),
            ),
            const SizedBox(height: 22),
            Padding(
              padding: const EdgeInsets.only(left: 6, bottom: 8),
              child: Text('新对话默认',
                  style: TextStyle(
                      fontSize: 12.5, color: scheme.onSurfaceVariant)),
            ),
            _sheetCard(context, [
              for (final m in permModes)
                _optionRow(
                  context: context,
                  icon: permIcons[m]!,
                  title: permTitle(m),
                  desc: permDesc(m),
                  selected: store.permissionMode == m,
                  onTap: () => _selectDefaultMode(m),
                ),
            ]),
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.only(left: 6, top: 6, bottom: 4),
              child: Text(
                '只影响之后新开的对话；某个对话单独设过「这次对话的权限」时以那个为准',
                style: TextStyle(
                    fontSize: 11.5,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.85)),
              ),
            ),
            const SizedBox(height: 14),
            Padding(
              padding: const EdgeInsets.only(left: 6, bottom: 8),
              child: Text('手机',
                  style: TextStyle(
                      fontSize: 12.5, color: scheme.onSurfaceVariant)),
            ),
            Container(
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                    color: scheme.outlineVariant.withValues(alpha: 0.35)),
              ),
              child: Column(
                children: [
                  SwitchListTile(
                    value: store.fileAccessEnabled,
                    onChanged: _busy ? null : _toggleFileAccess,
                    title: const Text('访问手机文件',
                        style: TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w600)),
                    subtitle: Text(
                      'AI 可读写手机存储'
                      '${st == null ? '' : (st.allFiles ? ' · 系统已授权所有文件访问' : ' · 系统未授权（打开会跳系统设置）')}',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                  Divider(
                      height: 1,
                      indent: 16,
                      endIndent: 16,
                      color: scheme.outlineVariant.withValues(alpha: 0.35)),
                  ListTile(
                    onTap: () =>
                        _showPhoneConfirmSheet(context, store).then((_) {
                      if (mounted) setState(() {});
                    }),
                    title: const Text('手机操控确认',
                        style: TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w600)),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(phoneConfirmTitle(store.phoneConfirm),
                            style: TextStyle(
                                fontSize: 13, color: scheme.onSurfaceVariant)),
                        const SizedBox(width: 2),
                        Icon(Icons.chevron_right_rounded,
                            color: scheme.onSurfaceVariant),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 22),
            Padding(
              padding: const EdgeInsets.only(left: 6, bottom: 8),
              child: Text('能力引导',
                  style: TextStyle(
                      fontSize: 12.5, color: scheme.onSurfaceVariant)),
            ),
            _sheetCard(context, [
              if (_st?.accessibilityRunning == true)
                ListTile(
                  enabled: !_busy,
                  onTap: _disableOwnAccessibility,
                  leading: Icon(Icons.accessibility_new, color: scheme.primary),
                  title: const Text('关闭当前应用的无障碍服务'),
                  subtitle: const Text('中止手机操控，不改变其他应用的授权'),
                ),
              ListTile(
                onTap: () async {
                  await Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => CapabilityOnboardingPage(store: store)));
                  _refresh();
                },
                leading: Icon(Icons.checklist_rounded, color: scheme.primary),
                title: const Text('想让 Lumo 帮你做哪些事',
                    style:
                        TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                subtitle: const Text(
                    '重新选择能力并逐项开启：读写文件 / 桌宠与悬浮窗 / 手机操控 / 后台持续运行 / 语音输入',
                    style: TextStyle(fontSize: 12)),
                trailing: Icon(Icons.chevron_right_rounded,
                    color: scheme.onSurfaceVariant),
              ),
            ]),
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Text(
                '说明：L3 高危操作（支付、输入密码、删除数据、银行卡/身份证等）在任何权限档下都强制确认，不会自动放行。',
                style: TextStyle(
                    fontSize: 11.5,
                    height: 1.5,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.85)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 能力引导页（「想让 Lumo 帮你做哪些事 · 选好后逐项开启」）
// ---------------------------------------------------------------------------

class _CapItem {
  final IconData icon;
  final String title;
  final String desc;
  final String? warn;

  const _CapItem(this.icon, this.title, this.desc, {this.warn});
}

const List<_CapItem> _capItems = <_CapItem>[
  _CapItem(Icons.folder_shared_outlined, '读写手机里的文件', '需要文件访问权限'),
  _CapItem(Icons.mood_outlined, '桌宠与悬浮窗', '需要悬浮窗权限'),
  _CapItem(Icons.touch_app_outlined, '手机操控', '需要无障碍和通知权限'),
  _CapItem(Icons.battery_charging_full_rounded, '后台持续运行', '任务跑完通知你，需要通知和后台权限'),
  _CapItem(Icons.mic_none_rounded, '语音输入', '需要麦克风权限',
      warn: '当前版本仅申请麦克风权限，离线语音识别模型暂未内置'),
];

class CapabilityOnboardingPage extends StatefulWidget {
  final AppStore store;
  const CapabilityOnboardingPage({super.key, required this.store});

  @override
  State<CapabilityOnboardingPage> createState() =>
      _CapabilityOnboardingPageState();
}

class _CapabilityOnboardingPageState extends State<CapabilityOnboardingPage> {
  SystemPermStatus? _st;
  final Set<int> _checked = <int>{0, 1, 2, 3, 4};
  bool _busy = false;

  AppStore get store => widget.store;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final st = await PhoneControl.permissionStatus();
    if (!mounted) return;
    setState(() => _st = st);
  }

  bool _granted(int i) {
    final st = _st;
    if (st == null) return false;
    switch (i) {
      case 0:
        return st.allFiles;
      case 1:
        return st.overlay;
      case 2:
        return st.accessibility && st.notifications;
      case 3:
        return st.battery && st.notifications;
      case 4:
        return st.microphone;
    }
    return false;
  }

  Future<void> _runSelected() async {
    if (_busy) return;
    setState(() => _busy = true);
    var st = _st ?? await PhoneControl.permissionStatus();
    final idx = _checked.toList()..sort();
    for (final i in idx) {
      if (!mounted) return;
      switch (i) {
        case 0:
          if (!st.allFiles) {
            st = await PhoneControl.requestAllFilesAccessAwait();
          }
          store.setFileAccessEnabled(st.allFiles);
          break;
        case 1:
          if (!st.overlay) {
            st = await PhoneControl.requestOverlayPermissionAwait();
          }
          break;
        case 2:
          if (!st.notifications) {
            st = await PhoneControl.requestAllRuntimePermissions();
          }
          if (!st.accessibility) {
            st = await PhoneControl.openAccessibilitySettingsAwait();
          }
          break;
        case 3:
          if (!st.battery || !st.notifications) {
            if (!st.notifications) {
              st = await PhoneControl.requestAllRuntimePermissions();
            }
            if (!st.battery) {
              st = await PhoneControl.requestBatteryOptimization();
            }
          }
          break;
        case 4:
          if (!st.microphone) {
            st = await PhoneControl.requestMicPermission();
          }
          break;
      }
      if (!mounted) return;
      setState(() => _st = st);
    }
    store.setOnboardingDone(true);
    if (!mounted) return;
    setState(() => _busy = false);
    final missing = <String>[];
    for (final i in idx) {
      if (!_granted(i)) missing.add(_capItems[i].title);
    }
    if (missing.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('所选能力已全部开启')));
    } else {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              '还有 ${missing.length} 项未开启：${missing.join('、')}。可稍后在 设置 → 权限 里重新开启')));
    }
    Navigator.of(context).pop(true);
  }

  void _skip() {
    store.setOnboardingDone(true);
    Navigator.of(context).pop(false);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 22),
          children: [
            // 顶部进度条（5 段）
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (var i = 0; i < 5; i++)
                  Container(
                    width: 22,
                    height: 3,
                    margin: const EdgeInsets.symmetric(horizontal: 4),
                    decoration: BoxDecoration(
                      color: i < 4
                          ? scheme.primary
                          : scheme.onSurfaceVariant.withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 30),
            Row(
              children: [
                Container(
                  width: 54,
                  height: 54,
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: Icon(Icons.verified_user_outlined,
                      size: 28, color: scheme.primary),
                ),
              ],
            ),
            const SizedBox(height: 18),
            const Text('想让 Lumo 帮你做哪些事',
                style: TextStyle(fontSize: 25, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Text('选好后逐项开启',
                style:
                    TextStyle(fontSize: 13.5, color: scheme.onSurfaceVariant)),
            const SizedBox(height: 20),
            _sheetCard(context, [
              for (var i = 0; i < _capItems.length; i++)
                InkWell(
                  onTap: () => setState(() {
                    if (_checked.contains(i)) {
                      _checked.remove(i);
                    } else {
                      _checked.add(i);
                    }
                  }),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
                    child: Row(
                      children: [
                        Icon(_capItems[i].icon,
                            size: 22, color: scheme.onSurfaceVariant),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(_capItems[i].title,
                                  style: const TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600)),
                              const SizedBox(height: 3),
                              Text(
                                '${_capItems[i].desc}'
                                '${_st == null ? '' : (_granted(i) ? ' · 已开启' : ' · 未开启')}',
                                style: TextStyle(
                                  fontSize: 12,
                                  height: 1.4,
                                  color: _granted(i)
                                      ? scheme.primary
                                      : scheme.onSurfaceVariant,
                                ),
                              ),
                              if (_capItems[i].warn != null) ...[
                                const SizedBox(height: 3),
                                Text(
                                  _capItems[i].warn!,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: scheme.tertiary,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        Checkbox(
                          value: _checked.contains(i),
                          onChanged: (v) => setState(() {
                            if (v == true) {
                              _checked.add(i);
                            } else {
                              _checked.remove(i);
                            }
                          }),
                        ),
                      ],
                    ),
                  ),
                ),
            ]),
            const SizedBox(height: 22),
            FilledButton(
              onPressed: _busy || _checked.isEmpty ? null : _runSelected,
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(52),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18)),
              ),
              child: Text(_busy ? '正在逐项开启…' : '开启所选',
                  style: const TextStyle(fontSize: 16)),
            ),
            const SizedBox(height: 6),
            Center(
              child: TextButton(
                onPressed: _busy ? null : _skip,
                child: const Text('跳过'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
