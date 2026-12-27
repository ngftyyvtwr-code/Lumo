import 'package:flutter/material.dart';

import '../api.dart';
import '../astrobox_bridge.dart';
import '../models.dart';
import '../phone_control.dart';
import '../permission_guide.dart';
import '../store.dart';
import '../tools.dart';
import '../watch_mouse.dart';
import '../widgets/focus_mode_card.dart';
import 'workbuddy_page.dart';
import 'skydive_console.dart';

class SettingsPage extends StatelessWidget {
  final AppStore store;
  const SettingsPage({super.key, required this.store});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: store,
      builder: (context, _) {
        final scheme = Theme.of(context).colorScheme;
        return Scaffold(
          appBar: AppBar(title: const Text('设置')),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
            children: [
              _sectionTitle(context, '外观'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('主题',
                          style: TextStyle(
                              fontSize: 13.5, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 10),
                      SegmentedButton<String>(
                        showSelectedIcon: false,
                        segments: const [
                          ButtonSegment(value: 'system', label: Text('跟随系统')),
                          ButtonSegment(value: 'light', label: Text('纯白')),
                          ButtonSegment(value: 'dark', label: Text('纯黑')),
                        ],
                        selected: {store.themeMode},
                        onSelectionChanged: (v) => store.setThemeMode(v.first),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          const Text('字号',
                              style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600)),
                          const Spacer(),
                          Text('${(store.fontScale * 100).round()}%',
                              style: TextStyle(
                                  fontSize: 12,
                                  color: scheme.onSurfaceVariant)),
                        ],
                      ),
                      Slider(
                        value: store.fontScale,
                        min: 0.85,
                        max: 1.3,
                        divisions: 9,
                        label: '${(store.fontScale * 100).round()}%',
                        semanticFormatterCallback: (v) =>
                            '字号 ${(v * 100).round()}%',
                        onChanged: (v) => store.setFontScale(
                            double.parse(v.toStringAsFixed(2))),
                      ),
                    ],
                  ),
                ),
              ),
              _sectionTitle(context, '模型渠道'),
              if (store.channels.isEmpty)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      '还没有渠道。添加一个 OpenAI 兼容的服务：填 Base URL（到 /v1 为止）、API Key，再拉取或手填模型 ID。',
                      style: TextStyle(
                          fontSize: 12.5,
                          height: 1.6,
                          color: scheme.onSurfaceVariant),
                    ),
                  ),
                )
              else
                for (final c in store.channels)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Card(
                      child: ListTile(
                        contentPadding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
                        leading: Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: scheme.primary.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(13),
                          ),
                          child: Icon(Icons.dns_outlined,
                              size: 19, color: scheme.primary),
                        ),
                        title: Row(
                          children: [
                            Flexible(
                              child: Text(c.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600)),
                            ),
                            if (c.id == store.currentChannelId)
                              Padding(
                                padding: const EdgeInsets.only(left: 6),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 6, vertical: 1),
                                  decoration: BoxDecoration(
                                    color: scheme.primary
                                        .withValues(alpha: 0.12),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text('使用中',
                                      style: TextStyle(
                                          fontSize: 9.5,
                                          color: scheme.primary,
                                          fontWeight: FontWeight.w600)),
                                ),
                              ),
                          ],
                        ),
                        subtitle: Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Text(
                            c.isWorkBuddyUi
                                ? '界面驱动 · 一次性问答（不支持工具调用）\n包名 com.tencent.workbuddy.app'
                                : '${c.model} · ${_channelKeyTail(c)}\n${c.baseUrl}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 11,
                                height: 1.4,
                                color: scheme.onSurfaceVariant),
                          ),
                        ),
                        isThreeLine: true,
                        trailing: PopupMenuButton<String>(
                          icon: const Icon(Icons.more_horiz, size: 20),
                          onSelected: (v) async {
                            if (v == 'use') store.selectChannel(c.id);
                            if (v == 'edit') {
                              final edited = await showDialog<ModelChannel>(
                                context: context,
                                builder: (_) =>
                                    ChannelEditDialog(initial: c),
                              );
                              if (edited != null) store.upsertChannel(edited);
                            }
                            if (v == 'delete') {
                              if (!context.mounted) return;
                              final ok = await showDialog<bool>(
                                context: context,
                                builder: (ctx) => AlertDialog(
                                  title: const Text('删除渠道'),
                                  content: Text(
                                      '确定删除「${c.name}」吗？删除后需要重新填写 Base URL 和 API Key。'),
                                  actions: [
                                    TextButton(
                                        onPressed: () =>
                                            Navigator.of(ctx).pop(false),
                                        child: const Text('取消')),
                                    FilledButton(
                                      style: FilledButton.styleFrom(
                                          backgroundColor:
                                              Theme.of(ctx).colorScheme.error,
                                          foregroundColor: Theme.of(ctx)
                                              .colorScheme
                                              .onError),
                                      onPressed: () =>
                                          Navigator.of(ctx).pop(true),
                                      child: const Text('删除'),
                                    ),
                                  ],
                                ),
                              );
                              if (ok == true) store.removeChannel(c.id);
                            }
                          },
                          itemBuilder: (_) => [
                            if (c.id != store.currentChannelId)
                              const PopupMenuItem(
                                  value: 'use', child: Text('设为当前')),
                            const PopupMenuItem(
                                value: 'edit', child: Text('编辑')),
                            const PopupMenuItem(
                                value: 'delete', child: Text('删除')),
                          ],
                        ),
                        onTap: () async {
                          final edited = await showDialog<ModelChannel>(
                            context: context,
                            builder: (_) => ChannelEditDialog(initial: c),
                          );
                          if (edited != null) store.upsertChannel(edited);
                        },
                      ),
                    ),
                  ),
              const SizedBox(height: 4),
              SizedBox(
                width: double.infinity,
                child: FilledButton.tonalIcon(
                  onPressed: () => _quickAddDeepSeek(context),
                  icon: const Icon(Icons.bolt_rounded, size: 18),
                  label: const Text('快捷添加 DeepSeek'),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: () async {
                    final created = await showDialog<ModelChannel>(
                      context: context,
                      builder: (_) => const ChannelEditDialog(),
                    );
                    if (created != null) store.upsertChannel(created);
                  },
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('添加其他模型渠道'),
                ),
              ),
              const SizedBox(height: 8),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.hub_outlined),
                  title: const Text('WorkBuddy 外脑（界面驱动）'),
                  subtitle: const Text('不接 API，用 WorkBuddy App 自带思考能力；含一键真机测试与设置'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () {
                    Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => WorkBuddyPage(store: store),
                    ));
                  },
                ),
              ),
              _sectionTitle(context, '工具权限'),
              Card(
                child: Column(
                  children: [
                    SwitchListTile(
                      dense: true,
                      value: store.autoApproveAllTools,
                      onChanged: (v) => _toggleAutoApproveAll(context, v),
                      title: const Text('自动同意所有工具',
                          style: TextStyle(fontSize: 13.5)),
                      subtitle: Text(
                        store.autoApproveAllTools
                            ? '已开启：模型调用任何工具（含手机屏幕操作）都不再弹确认面板'
                            : '关闭时每次调用工具都会先询问你；开启后不用再一个一个确认',
                        style: const TextStyle(fontSize: 11.5),
                      ),
                      secondary: Icon(
                        Icons.verified_user_outlined,
                        size: 20,
                        color: store.autoApproveAllTools
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                    const Divider(height: 1, indent: 16, endIndent: 16),
                    SwitchListTile(
                      dense: true,
                      value: store.skydiveDslMode,
                      onChanged: (v) => store.setSkydiveDslMode(v),
                      title: const Text('Skydive DSL 模式',
                          style: TextStyle(fontSize: 13.5)),
                      subtitle: Text(
                        store.skydiveDslMode
                            ? '已开启：模型每轮只输出 Skydive DSL v2 动作（如 tap @n12 / swipe …），由本机执行器校验 TTL、页面绑定和安全等级后执行，不再走 JSON 工具调用'
                            : '已关闭：继续用原来的工具调用（function calling + JSON 参数）方式操作手机',
                        style: const TextStyle(fontSize: 11.5),
                      ),
                      secondary: Icon(
                        Icons.bolt_rounded,
                        size: 20,
                        color: store.skydiveDslMode
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                    const Divider(height: 1, indent: 16, endIndent: 16),
                    SwitchListTile(
                      dense: true,
                      value: store.unlimitedToolRounds,
                      onChanged: (v) => store.setUnlimitedToolRounds(v),
                      title: const Text('不限制工具调用轮数',
                          style: TextStyle(fontSize: 13.5)),
                      subtitle: Text(
                        store.unlimitedToolRounds
                            ? '已开启：单次任务没有轮数上限，会一直执行到完成；想中断随时点输入框右侧的「停止生成」'
                            : '已关闭：单次任务最多 200 轮工具调用，到上限会先暂停，回复「继续」接着做',
                        style: const TextStyle(fontSize: 11.5),
                      ),
                      secondary: Icon(
                        Icons.all_inclusive_rounded,
                        size: 20,
                        color: store.unlimitedToolRounds
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                    const Divider(height: 1, indent: 16, endIndent: 16),
                    ListTile(
                      dense: true,
                      onTap: () => _showToolPicker(context, store),
                      title: const Text('始终允许的工具', style: TextStyle(fontSize: 13.5)),
                      subtitle: Text(
                        store.autoAllowedTools.isEmpty
                            ? '暂无，每次调用都会询问你'
                            : store.autoAllowedTools.join('、'),
                        style: const TextStyle(fontSize: 11.5),
                      ),
                      trailing: TextButton(
                        onPressed: () => _showToolPicker(context, store),
                        child: const Text('选择'),
                      ),
                    ),
                    if (store.autoAllowedTools.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                        child: Wrap(
                          spacing: 8,
                          children: [
                            for (final t in store.autoAllowedTools.toList())
                              InputChip(
                                label: Text(t,
                                    style: const TextStyle(fontSize: 11)),
                                onDeleted: () async {
                                  final ok = await showDialog<bool>(
                                    context: context,
                                    builder: (ctx) => AlertDialog(
                                      title: const Text('取消始终允许'),
                                      content: Text(
                                          '不再自动允许「$t」？之后每次调用这个工具都会先询问你。'),
                                      actions: [
                                        TextButton(
                                            onPressed: () =>
                                                Navigator.of(ctx).pop(false),
                                            child: const Text('取消')),
                                        FilledButton(
                                          onPressed: () =>
                                              Navigator.of(ctx).pop(true),
                                          child: const Text('确定'),
                                        ),
                                      ],
                                    ),
                                  );
                                  if (ok == true) store.removeAutoAllowed(t);
                                },
                              ),
                          ],
                        ),
                      ),
                  const Divider(height: 1, indent: 16, endIndent: 16),
                    ListTile(
                      dense: true,
                      onTap: () => Navigator.of(context).push(MaterialPageRoute(
                          builder: (_) => SkydiveConsolePage(store: store))),
                      leading: Icon(Icons.terminal_rounded,
                          size: 20, color: scheme.onSurfaceVariant),
                      title: const Text('Skydive DSL 控制台',
                          style: TextStyle(fontSize: 13.5)),
                      subtitle: const Text('本地输入 DSL v2 直接操作手机（不经过模型），查看快照、digest 与回执',
                          style: TextStyle(fontSize: 11.5)),
                      trailing: Icon(Icons.chevron_right_rounded,
                          color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              _sectionTitle(context, '安全、保活与控制（v1.6 新增）'),
              Card(
                child: Column(
                  children: [
                    SwitchListTile(
                      dense: true,
                      value: store.normalToolSafetyEnabled,
                      onChanged: store.setNormalToolSafetyEnabled,
                      secondary: Icon(Icons.gpp_good_outlined,
                          size: 20,
                          color: store.normalToolSafetyEnabled
                              ? scheme.primary
                              : scheme.onSurfaceVariant),
                      title: const Text('普通模式安全闸 + 密码/卡号保护',
                          style: TextStyle(fontSize: 13.5)),
                      subtitle: const Text(
                          '开启后普通工具模式也走 L1–L4 安全评估：点按前识别目标按钮文字，「充值/支付/删除」等高危词即使开了自动同意也必弹确认；密码框自动识别；屏幕里的银行卡号/身份证号自动打码',
                          style: TextStyle(fontSize: 11.5)),
                    ),
                    const Divider(height: 1, indent: 16, endIndent: 16),
                    SwitchListTile(
                      dense: true,
                      value: store.paymentAppGuard,
                      onChanged: store.setPaymentAppGuard,
                      secondary: Icon(Icons.account_balance_outlined,
                          size: 20,
                          color: store.paymentAppGuard
                              ? scheme.primary
                              : scheme.onSurfaceVariant),
                      title: const Text('支付 / 银行类 App 内防误触',
                          style: TextStyle(fontSize: 13.5)),
                      subtitle: const Text(
                          '开启后支付宝、云闪付、手机银行等应用内普通点击需确认（系统返回键除外）；可在下方「不碰名单」直接禁止进入指定 App',
                          style: TextStyle(fontSize: 11.5)),
                    ),
                    const Divider(height: 1, indent: 16, endIndent: 16),
                    SwitchListTile(
                      dense: true,
                      value: store.notificationApprovalEnabled,
                      onChanged: store.setNotificationApprovalEnabled,
                      secondary: Icon(Icons.notifications_active_outlined,
                          size: 20,
                          color: store.notificationApprovalEnabled
                              ? scheme.primary
                              : scheme.onSurfaceVariant),
                      title: const Text('通知栏直接「允许 / 拒绝」审批',
                          style: TextStyle(fontSize: 13.5)),
                      subtitle: const Text(
                          '待确认操作同时出现在通知栏，在其他 App 里下拉通知直接点「允许」即可继续（不用切回 App，且只点一次）。30 秒未选择自动拒绝',
                          style: TextStyle(fontSize: 11.5)),
                    ),
                    const Divider(height: 1, indent: 16, endIndent: 16),
                    SwitchListTile(
                      dense: true,
                      value: store.foregroundServiceEnabled,
                      onChanged: store.setForegroundServiceEnabled,
                      secondary: Icon(Icons.shield_moon_outlined,
                          size: 20,
                          color: store.foregroundServiceEnabled
                              ? scheme.primary
                              : scheme.onSurfaceVariant),
                      title: const Text('前台服务保活（防后台被杀）',
                          style: TextStyle(fontSize: 13.5)),
                      subtitle: const Text(
                          '任务运行时启动前台服务与唤醒锁，常驻通知显示当前步骤，附「暂停/继续」「停止任务」按钮，任务结束自动关闭',
                          style: TextStyle(fontSize: 11.5)),
                    ),
                    const Divider(height: 1, indent: 16, endIndent: 16),
                    SwitchListTile(
                      dense: true,
                      value: store.floatingOverlayEnabled,
                      onChanged: store.setFloatingOverlayEnabled,
                      secondary: Icon(Icons.picture_in_picture_alt_outlined,
                          size: 20,
                          color: store.floatingOverlayEnabled
                              ? scheme.primary
                              : scheme.onSurfaceVariant),
                      title: const Text('灵动岛 / 超级岛',
                          style: TextStyle(fontSize: 13.5)),
                      subtitle: const Text(
                          '任务运行时顶部实时显示进度与计时；小米澎湃OS 原生灵动岛已就绪时走系统原生岛，其余自动用挖孔处纯黑胶囊悬浮岛兜底，绝不双开也不消失',
                          style: TextStyle(fontSize: 11.5)),
                    ),
                    const Divider(height: 1, indent: 16, endIndent: 16),
                    ListTile(
                      dense: true,
                      leading: Icon(Icons.visibility_outlined,
                          size: 20, color: scheme.primary),
                      title: const Text('预览灵动岛效果',
                          style: TextStyle(fontSize: 13.5)),
                      subtitle: const Text(
                          '立即弹出灵动岛预览：展开大岛、摘要小岛、完成结果岛（小米原生岛权限已开时直接预览系统原生岛）',
                          style: TextStyle(fontSize: 11.5)),
                      trailing: const Icon(Icons.chevron_right, size: 18),
                      onTap: () => _previewIslandSheet(context, store),
                    ),
                    const Divider(height: 1, indent: 16, endIndent: 16),
                    const _HyperIslandPanel(),
                    const Divider(height: 1, indent: 16, endIndent: 16),
                    ListTile(
                      dense: true,
                      leading: Icon(Icons.layers_outlined,
                          size: 20, color: scheme.onSurfaceVariant),
                      title: const Text('悬浮窗权限检查 / 去授权',
                          style: TextStyle(fontSize: 13.5)),
                      subtitle: const Text('检查当前系统悬浮窗授权状态；未授权点右侧按钮去开启',
                          style: TextStyle(fontSize: 11.5)),
                      trailing: TextButton(
                        onPressed: () async {
                          var ok = await PhoneControl.overlayPermission();
                          if (!ok) {
                            ok = await PhoneControl.requestOverlayPermission();
                          }
                          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                              content: Text(ok
                                  ? '悬浮窗权限已开启，运行任务时会自动显示控制胶囊'
                                  : '暂未开启悬浮窗权限：可在系统设置「应用管理 → Lumo → 显示在其他应用上层」手动开启')));
                        },
                        child: const Text('检查/授权'),
                      ),
                    ),
                    const Divider(height: 1, indent: 16, endIndent: 16),
                    ListTile(
                      dense: true,
                      leading: Icon(Icons.block_rounded,
                          size: 20, color: scheme.onSurfaceVariant),
                      title: const Text('不碰名单（禁止进入的 App 包名）',
                          style: TextStyle(fontSize: 13.5)),
                      subtitle: Text(
                        store.blockedPackagesText.isEmpty
                            ? '点击添加，例如 com.tencent.mm（逗号或换行分隔多个）'
                            : store.blockedPackagesText,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11.5),
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => _editBlockedPackages(context, store),
                    ),
                    const Divider(height: 1, indent: 16, endIndent: 16),
                    ListTile(
                      dense: true,
                      leading: Icon(Icons.key_rounded,
                          size: 20, color: scheme.primary),
                      title: const Text('API Key 密钥库加密存储',
                          style: TextStyle(fontSize: 13.5)),
                      subtitle: const Text(
                          '渠道 API Key 已改用 Android Keystore（AES-GCM）加密落盘，不再明文写入配置文件；历史明文 Key 会自动迁移加密',
                          style: TextStyle(fontSize: 11.5)),
                    ),
                  ],
                ),
              ),
              _sectionTitle(context, '屏幕操作（无障碍）'),
              _AccessibilityCard(store: store),
              _sectionTitle(context, '手表鼠标（腕上触控板）'),
              const _WatchMouseCard(),
              _sectionTitle(context, '专注模式（识题 → 手环答案）'),
              FocusModeCard(store: store),
              const SizedBox(height: 10),
              _WatchSyncCard(store: store),
              _sectionTitle(context, '通知'),
              AnimatedBuilder(
                animation: store,
                builder: (context, _) {
                  final on = store.notifyOnEvents;
                  return Card(
                    child: Column(
                      children: [
                        SwitchListTile(
                          dense: true,
                          value: on,
                          onChanged: (v) => store.setNotifyOnEvents(v),
                          secondary: Icon(
                            Icons.notifications_outlined,
                            size: 20,
                            color: on ? scheme.primary : scheme.onSurfaceVariant,
                          ),
                          title: const Text('任务提醒通知',
                              style: TextStyle(fontSize: 13.5)),
                          subtitle: Text(
                            on
                                ? '已开启：App 在后台时，助手回复完成或需要你确认工具调用会发通知提醒，点通知直接回到对话'
                                : '已关闭：App 在后台完成时不再发通知',
                            style: const TextStyle(fontSize: 11.5),
                          ),
                        ),
                        const Divider(height: 1, indent: 16, endIndent: 16),
                        ListTile(
                          dense: true,
                          leading: Icon(Icons.send_outlined,
                              size: 20, color: scheme.onSurfaceVariant),
                          title: const Text('发送一条测试通知',
                              style: TextStyle(fontSize: 13.5)),
                          subtitle: const Text('验证系统是否允许「Lumo」发通知',
                              style: TextStyle(fontSize: 11.5)),
                          trailing: TextButton(
                            onPressed: () async {
                              final ok = await PhoneControl.notify(
                                  'Lumo', '这是一条测试通知：看到它就说明通知功能正常 ✓',
                                  id: 1099);
                              if (!context.mounted) return;
                              ScaffoldMessenger.of(context)
                                ..hideCurrentSnackBar()
                                ..showSnackBar(SnackBar(
                                  content: Text(ok
                                      ? '已发送测试通知，下拉通知栏看看'
                                      : '发不出通知：请到系统设置里允许「Lumo」发送通知'),
                                ));
                            },
                            child: const Text('发送'),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
              _sectionTitle(context, '关于'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Lumo 1.8.5',
                          style: TextStyle(
                              fontSize: 14, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 6),
                      Text(
                        '一个 Flutter 写的手机端 Agent 客户端，对标 DSH Go 的形态：会话、流式对话、工具调用审批、模型渠道与主机切换、深浅色主题、无障碍屏幕操作。',
                        style: TextStyle(
                            fontSize: 12.5,
                            height: 1.6,
                            color: scheme.onSurfaceVariant),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        '说明：模型请求会直接发往你在设置里填写的服务商，App 不做中转；API Key 只保存在本机。请勿在公用设备上填写密钥。',
                        style: TextStyle(
                            fontSize: 11.5,
                            height: 1.55,
                            color: scheme.onSurfaceVariant
                                .withValues(alpha: 0.8)),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _sectionTitle(BuildContext context, String text) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.3,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  /// 「快捷添加 DeepSeek」：只填 API Key，其余预置；保存前先探测模型列表。
  Future<void> _quickAddDeepSeek(BuildContext context) async {
    final channel = await showDialog<ModelChannel>(
      context: context,
      builder: (_) => _DeepSeekQuickAddDialog(store: store),
    );
    if (channel != null && context.mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text('已添加并切换到「${channel.name}」· ${channel.model}'),
        ));
    }
  }

  /// 打开「自动同意所有工具」前确认一次，避免误触后模型直接执行敏感操作。
  Future<void> _toggleAutoApproveAll(BuildContext context, bool v) async {
    if (!v) {
      store.setAutoApproveAllTools(false);
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('自动同意所有工具'),
        content: const Text('开启后，模型调用任何工具（包括点击屏幕、输入文字、打开 App 等手机操作）都会直接执行，不再弹出确认面板。确定开启吗？'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('开启')),
        ],
      ),
    );
    if (ok == true) store.setAutoApproveAllTools(true);
  }
}

String _channelKeyTail(ModelChannel c) {
  final k = c.apiKey.trim();
  if (k.isEmpty) return 'Key 未填';
  final tail = k.length >= 4 ? k.substring(k.length - 4) : k;
  return 'Key 尾号 $tail';
}

Future<void> _previewIslandSheet(BuildContext context, AppStore store) async {
  final st = await PhoneControl.hyperIslandStatus();
  final usingNative = st['usingNative'] == true;
  if (!usingNative) {
    var ok = await PhoneControl.overlayPermission();
    if (!ok) {
      ok = await PhoneControl.requestOverlayPermission();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('未开启系统原生超级岛权限时需要悬浮窗权限显示纯黑胶囊；可稍后在系统设置开启悬浮窗')));
      }
      if (!ok) return;
    }
  }
  if (!store.floatingOverlayEnabled) {
    store.setFloatingOverlayEnabled(true);
  }
  if (!context.mounted) return;
  showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (ctx) => Container(
      margin: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Theme.of(ctx).colorScheme.surface,
        borderRadius: BorderRadius.circular(24),
      ),
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 6),
              child: Text('小米超级岛 · 灵动岛预览',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
            ),
            ListTile(
              leading: const Icon(Icons.auto_awesome_rounded),
              title: const Text('大岛（展开态：贴顶纯黑圆角卡）'),
              subtitle: const Text('从顶部小胶囊弹性展开，5 秒后自动收回小岛'),
              onTap: () {
                Navigator.of(ctx).pop();
                PhoneControl.previewIsland(mode: 'auto');
              },
            ),
            ListTile(
              leading: const Icon(Icons.circle_outlined),
              title: const Text('小岛（摘要态：挖孔纯黑胶囊）'),
              subtitle: const Text('图标 + 计时极简显示，点一下弹性展开大岛'),
              onTap: () {
                Navigator.of(ctx).pop();
                PhoneControl.previewIsland(mode: 'compact');
              },
            ),
            ListTile(
              leading: const Icon(Icons.task_alt_rounded),
              title: const Text('完成岛（结果摘要 + 复制/打开）'),
              subtitle: const Text('完成后弹出，点「复制」写入剪贴板自动收起'),
              onTap: () {
                Navigator.of(ctx).pop();
                PhoneControl.previewIsland(mode: 'result');
              },
            ),
            ListTile(
              leading: const Icon(Icons.cell_tower_rounded),
              title: const Text('原生超级岛直连测试（小米 HyperOS）'),
              subtitle: const Text('直接向系统原生灵动岛发送测试通知，检验原生上岛是否真实生效'),
              onTap: () async {
                Navigator.of(ctx).pop();
                final st = await PhoneControl.previewHyperIsland(mode: 'nativeTest');
                if (!context.mounted) return;
                final sentOk = st['sentOk'] == true;
                final bypassed = st['shizukuBypassed'] == true;
                final fallback = st['fallbackFloating'] == true;
                final msg = sentOk
                    ? (bypassed
                        ? '已通过 Shizuku 国行绕过发送到系统原生灵动岛！请查看手机挖孔处。若未显示请确认系统「超级岛/焦点通知」与「悬浮通知」权限已开'
                        : '已向系统原生灵动岛通道发出通知！请查看手机挖孔处；若未显示，请开启系统「焦点通知/超级岛」权限')
                    : fallback
                        ? '原生直发未通过检测，已为你展示悬浮岛预览。可在「小米超级岛」面板检查权限或开启 Shizuku 国行绕过'
                        : '原生通知已投递（异步），请查看手机顶部挖孔处的系统灵动岛';
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                    duration: const Duration(seconds: 6),
                    content: Text(msg)));
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    ),
  );
}

class _HyperIslandPanel extends StatefulWidget {
  const _HyperIslandPanel();

  @override
  State<_HyperIslandPanel> createState() => _HyperIslandPanelState();
}

class _HyperIslandPanelState extends State<_HyperIslandPanel>
    with WidgetsBindingObserver {
  Map<String, dynamic> _st = <String, dynamic>{};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final m = await PhoneControl.hyperIslandStatus();
    if (!mounted) return;
    setState(() {
      _st = m;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final preferred = _st['nativePreferred'] != false;
    final protoName = (_st['protocolName'] ?? '').toString();
    final modeLabel = (_st['modeLabel'] ?? '').toString();
    final usingNative = _st['usingNative'] == true;
    final isXiaomi = _st['xiaomi'] == true;
    final isCn = _st['isCnRom'] == true;
    final shizInstalled = _st['shizukuInstalled'] == true;
    final shizRunning = _st['shizukuRunning'] == true;
    final shizGranted = _st['shizukuGranted'] == true;
    final shizReady = _st['shizukuReady'] == true;
    final canFocus = _st['canShowFocus'] == true;
    final notifOk = _st['notificationsGranted'] == true;
    final bypassOn = _st['shizukuBypassEnabled'] != false;

    final Color statusColor = usingNative ? Colors.green : scheme.tertiary;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          dense: true,
          value: preferred,
          onChanged: (v) async {
            await PhoneControl.setNativeIslandEnabled(v);
            await _refresh();
          },
          secondary: Icon(Icons.rocket_launch_outlined,
              size: 20, color: preferred ? scheme.primary : scheme.onSurfaceVariant),
          title: const Text('小米原生超级岛优先', style: TextStyle(fontSize: 13.5)),
          subtitle: Text(
            _loading ? '正在检测系统超级岛支持状态…' : '$modeLabel\n$protoName',
            style: TextStyle(fontSize: 11.5, color: _loading ? null : statusColor, height: 1.35),
          ),
        ),
        if (isXiaomi || _loading) ...[
          SwitchListTile(
            dense: true,
            value: bypassOn,
            onChanged: (v) async {
              await PhoneControl.setShizukuBypassEnabled(v);
              await _refresh();
            },
            secondary: Icon(Icons.shield_outlined, size: 20,
                color: bypassOn ? scheme.primary : scheme.onSurfaceVariant),
            title: const Text('Shizuku 国行白名单绕过', style: TextStyle(fontSize: 13.5)),
            subtitle: Text(
              shizReady
                  ? 'Shizuku 已就绪 ✅ 上原生岛时将自动短暂绕过 XMSF 白名单拦截'
                  : '当前是国行 ROM：${isCn ? "小米限制了未审批应用进入原生灵动岛" : "若为国际版可直接走系统权限"}，开启此绕过可进原生岛',
              style: const TextStyle(fontSize: 11.5, height: 1.35),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _chip(!notifOk ? '通知权限：未开' : '通知权限：已开', notifOk),
                _chip(!canFocus ? '焦点/超级岛权限：未开' : '焦点/超级岛权限：已开', canFocus),
                _chip(
                  !shizInstalled
                      ? 'Shizuku：未安装'
                      : (!shizRunning ? 'Shizuku：未运行' : (!shizGranted ? 'Shizuku：未授权' : 'Shizuku：已就绪')),
                  shizReady,
                ),
              ],
            ),
          ),
          if (shizReady) ...[
            Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                child: Text(
                  usingNative
                      ? '全部就绪！现在跑任务，Lumo的进度会直接显示在你的小米原生灵动岛里。'
                      : 'Shizuku 已就绪，但上方系统权限（通知 / 焦点通知或超级岛）还没全开，点下方按钮去打开即可上原生岛。',
                  style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant, height: 1.4),
                ),
              ),
          ] else if (isCn) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: scheme.tertiaryContainer.withOpacity(0.45),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '为什么之前在小米灵动岛里看不到？\n'
                  '国行澎湃 OS 只允许高德、美团等审批过的应用进原生灵动岛，普通应用直接发会被系统拦截。\n'
                  '按下面步骤 1→2→3 配好 Shizuku（全程在手机上操作，约 2 分钟），再开第 4 步系统权限，就能真正进原生灵动岛。',
                  style: TextStyle(fontSize: 11.5, color: scheme.onSurface, height: 1.45),
                ),
              ),
            ),
          ],
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!shizInstalled)
                  ElevatedButton.icon(
                    onPressed: _busy ? null : () => _installShizuku(),
                    icon: const Icon(Icons.download_rounded, size: 18),
                    label: Text(_busy ? '正在准备安装包…' : '① 一键安装 Shizuku（已内置 2.5MB 官方包）',
                        style: const TextStyle(fontSize: 12.5)),
                  ),
                if (shizInstalled && !shizRunning) ...[
                  ElevatedButton.icon(
                    onPressed: () async {
                      await PhoneControl.openShizukuApp();
                    },
                    icon: const Icon(Icons.play_circle_outline_rounded, size: 18),
                    label: const Text('② 打开 Shizuku，点「通过无线调试启动」→ 点「启动」',
                        style: TextStyle(fontSize: 12)),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 4, bottom: 4),
                    child: Text(
                      '小提示：在 Shizuku 启动页按提示去「开发者选项 → 无线调试」开无线调试并配对即可，手机上就能完成，不用连电脑。启动后回到本页会自动识别。',
                      style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant, height: 1.35),
                    ),
                  ),
                ],
                if (shizRunning && !shizGranted)
                  ElevatedButton.icon(
                    onPressed: _busy ? null : _requestShizuku,
                    icon: const Icon(Icons.verified_user_outlined, size: 18),
                    label: Text(_busy ? '请在弹窗中点击允许…' : '③ 授予Lumo Shizuku 权限',
                        style: const TextStyle(fontSize: 12.5)),
                  ),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () async {
                          await PhoneControl.openShizukuFocusSettings();
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                                duration: Duration(seconds: 5),
                                content: Text('请在打开的页面里开启：① 允许通知 ② 超级岛（或「焦点通知/在状态栏显示」）③ 允许悬浮通知，然后返回这里')));
                          }
                        },
                        icon: const Icon(Icons.settings_suggest_outlined, size: 16),
                        label: const Text('④ 开系统超级岛/悬浮通知权限', style: TextStyle(fontSize: 11.5)),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton.icon(
                      onPressed: _refresh,
                      icon: const Icon(Icons.refresh_rounded, size: 15),
                      label: const Text('刷新状态', style: TextStyle(fontSize: 11.5)),
                    ),
                  ],
                ),
                Text(
                  '兜底保障：原生岛未就绪时，任务状态会显示在挖孔处的跨 App 悬浮灵动岛上；原生岛一就绪就自动收起悬浮岛，绝不双开、绝不两头空。',
                  style: TextStyle(fontSize: 10.5, color: scheme.onSurfaceVariant, height: 1.35),
                ),
              ],
            ),
          ),
        ] else
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Text(
              '当前设备非小米澎湃 OS，任务运行时自动在屏幕挖孔处显示小米风跨 App 悬浮灵动岛。',
              style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
            ),
          ),
      ],
    );
  }

  bool _busy = false;

  Widget _chip(String label, bool ok) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: ok ? Colors.green.withOpacity(0.12) : Colors.orange.withOpacity(0.14),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: TextStyle(fontSize: 10.5, color: ok ? Colors.green.shade700 : Colors.orange.shade800),
      ),
    );
  }

  Future<void> _installShizuku() async {
    setState(() => _busy = true);
    final r = await PhoneControl.installBundledShizuku();
    if (!mounted) return;
    setState(() => _busy = false);
    if (r == 'needInstallPermission') {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          duration: Duration(seconds: 5),
          content: Text('系统要求先允许「安装未知应用」：已在设置页为Lumo打开该开关，然后按返回键回来再点一次安装')));
    } else if (r == 'launched') {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          duration: Duration(seconds: 5),
          content: Text('已弹出 Shizuku 系统安装界面，点「安装」→ 装完点「打开」，按提示无线调试启动它')));
    } else {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('调起安装失败：$r')));
    }
    await _refresh();
  }

  Future<void> _requestShizuku() async {
    setState(() => _busy = true);
    final ok = await PhoneControl.requestShizukuPermission();
    if (!mounted) return;
    setState(() => _busy = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(ok ? '✓ Shizuku 授权成功！再点下方「开系统超级岛/悬浮通知权限」完成最后一步即可' : '未获得 Shizuku 授权，请重试并在弹窗点「允许」')));
    await _refresh();
  }
}

class ChannelEditDialog extends StatefulWidget {
  final ModelChannel? initial;
  const ChannelEditDialog({super.key, this.initial});

  @override
  State<ChannelEditDialog> createState() => _ChannelEditDialogState();
}

class _ChannelEditDialogState extends State<ChannelEditDialog> {
  late final TextEditingController _name =
      TextEditingController(text: widget.initial?.name ?? '');
  late final TextEditingController _base =
      TextEditingController(text: widget.initial?.baseUrl ?? '');
  late final TextEditingController _key =
      TextEditingController(text: widget.initial?.apiKey ?? '');
  late final TextEditingController _model =
      TextEditingController(text: widget.initial?.model ?? '');

  bool _loading = false;
  bool _saving = false;
  bool _obscure = true;
  String? _error;
  String? _ok;
  late bool _isWorkBuddyKind =
      widget.initial?.kind == 'workbuddy_ui';

  @override
  void dispose() {
    _name.dispose();
    _base.dispose();
    _key.dispose();
    _model.dispose();
    super.dispose();
  }

  ModelChannel _build() {
    if (_isWorkBuddyKind) {
      return ModelChannel(
        id: widget.initial?.id ??
            DateTime.now().microsecondsSinceEpoch.toString(),
        name: _name.text.trim().isEmpty ? 'WorkBuddy App（界面驱动）' : _name.text.trim(),
        baseUrl: '',
        apiKey: 'workbuddy_ui',
        model: 'workbuddy-ui',
        kind: 'workbuddy_ui',
      );
    }
    return ModelChannel(
      id: widget.initial?.id ??
          DateTime.now().microsecondsSinceEpoch.toString(),
      name: _name.text.trim().isEmpty ? _hostOf(_base.text) : _name.text.trim(),
      baseUrl: _base.text.trim(),
      apiKey: _key.text.trim(),
      model: _model.text.trim(),
      kind: 'openai',
    );
  }

  String _hostOf(String url) {
    final t = url.replaceFirst(RegExp(r'^https?://'), '');
    return t.split('/').first.isEmpty ? '新渠道' : t.split('/').first;
  }

  Future<void> _fetchModels() async {
    if (_base.text.trim().isEmpty) {
      setState(() => _error = '先填 Base URL，例如 https://api.deepseek.com/v1');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
      _ok = null;
    });
    final sw = Stopwatch()..start();
    try {
      final models = await ApiClient.listModels(_build());
      sw.stop();
      if (!mounted) return;
      setState(() {
        _loading = false;
        _ok = '连通正常，延迟 ${sw.elapsedMilliseconds} ms，共 ${models.length} 个模型';
      });
      final picked = await showModalBottomSheet<String>(
        context: context,
        backgroundColor: Colors.transparent,
        isScrollControlled: true,
        builder: (ctx) {
          final scheme = Theme.of(ctx).colorScheme;
          return Container(
            margin: const EdgeInsets.all(12),
            height: MediaQuery.of(ctx).size.height * 0.6,
            decoration: BoxDecoration(
              color: scheme.surface,
              borderRadius: BorderRadius.circular(24),
            ),
            child: Column(
              children: [
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('选择模型',
                      style: TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w700)),
                ),
                Expanded(
                  child: ListView.builder(
                    itemCount: models.length,
                    itemBuilder: (_, i) => ListTile(
                      dense: true,
                      title: Text(models[i],
                          style: const TextStyle(
                              fontSize: 13, fontFamily: 'monospace')),
                      onTap: () => Navigator.of(ctx).pop(models[i]),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      );
      if (picked != null) {
        setState(() => _model.text = picked);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = describeError(e);
      });
    }
  }

  Future<void> _save() async {
    if (_loading || _saving) return;
    final c = _build();
    if (c.kind == 'workbuddy_ui') {
      Navigator.of(context).pop(c);
      return;
    }
    if (c.baseUrl.isEmpty) {
      setState(() => _error = 'Base URL 不能为空');
      return;
    }
    if (c.model.isEmpty) {
      setState(() => _error = '模型 ID 不能为空（可先点「拉取模型」）');
      return;
    }
    final init = widget.initial;
    // 编辑时只改了名称/模型、地址和 Key 没动，无需重新探测
    final unchanged = init != null &&
        init.baseUrl == c.baseUrl &&
        init.apiKey == c.apiKey;
    if (unchanged) {
      Navigator.of(context).pop(c);
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
      _ok = null;
    });
    String? failMsg;
    var reachable = false;
    try {
      await ApiClient.listModels(c);
      reachable = true;
    } catch (e) {
      failMsg = describeError(e);
    }
    if (!mounted) return;
    setState(() => _saving = false);
    if (reachable) {
      Navigator.of(context).pop(c);
      return;
    }

    final force = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('连通性检查未通过'),
        content: Text('$failMsg\n\n仍要保存这个渠道吗？保存后对话可能会失败。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('返回修改')),
          FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('仍然保存')),
        ],
      ),
    );
    if (force == true && mounted) Navigator.of(context).pop(c);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(widget.initial == null ? '添加模型渠道' : '编辑渠道',
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.initial == null) ...[
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment<bool>(
                      value: false,
                      label: Text('API 模型渠道', style: TextStyle(fontSize: 12)),
                    ),
                    ButtonSegment<bool>(
                      value: true,
                      label: Text('WorkBuddy 界面驱动', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                  selected: {_isWorkBuddyKind},
                  onSelectionChanged: (s) =>
                      setState(() => _isWorkBuddyKind = s.first),
                ),
                const SizedBox(height: 12),
              ],
              if (_isWorkBuddyKind) ...[
                TextField(
                  controller: _name,
                  decoration: const InputDecoration(
                    labelText: '渠道名称（可留空）',
                    hintText: 'WorkBuddy App（界面驱动）',
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  'UI 驱动，仅一次性问答、不支持工具调用。直接使用手机已登录的 WorkBuddy App，不需要 Base URL / API Key。失败时按「WorkBuddy 外脑」页的开关自动回退到 API 渠道。',
                  style: TextStyle(fontSize: 12, height: 1.45, color: scheme.onSurfaceVariant),
                ),
              ] else ...[
              TextField(
                controller: _base,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(
                  labelText: 'Base URL',
                  hintText: 'https://api.deepseek.com/v1',
                  helperText: '填到 /v1 为止，不要带 /chat/completions',
                  helperMaxLines: 2,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _key,
                obscureText: _obscure,
                decoration: InputDecoration(
                  labelText: 'API Key',
                  suffixIcon: IconButton(
                    icon: Icon(
                        _obscure
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                        size: 19),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _model,
                      decoration: const InputDecoration(
                        labelText: '模型 ID',
                        hintText: 'deepseek-chat',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: FilledButton.tonal(
                      onPressed: (_loading || _saving) ? null : _fetchModels,
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 14),
                      ),
                      child: _loading
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child:
                                  CircularProgressIndicator(strokeWidth: 2))
                          : const Text('拉取模型',
                              style: TextStyle(fontSize: 12.5)),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _name,
                decoration: const InputDecoration(
                  labelText: '渠道名称（可留空）',
                  hintText: '例如 DeepSeek 官方',
                ),
              ),
              ],
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(_error!,
                      style: TextStyle(fontSize: 11.5, color: scheme.error)),
                ),
              if (_ok != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(_ok!,
                      style: const TextStyle(
                          fontSize: 11.5, color: Color(0xFF2E9E6B))),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消')),
        FilledButton(
          onPressed: (_loading || _saving) ? null : _save,
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('保存'),
        ),
      ],
    );
  }
}

/// 设置页「屏幕操作（无障碍）」卡片：展示服务状态 + 跳转系统无障碍设置
class _AccessibilityCard extends StatefulWidget {
  final AppStore store;
  const _AccessibilityCard({required this.store});

  @override
  State<_AccessibilityCard> createState() => _AccessibilityCardState();
}

class _AccessibilityCardState extends State<_AccessibilityCard>
    with WidgetsBindingObserver {
  PhoneControlStatus? _status;
  SystemPermStatus? _perms;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final s = await PhoneControl.status();
    final p = await PhoneControl.permissionStatus();
    if (!mounted) return;
    setState(() {
      _status = s;
      _perms = p;
    });
  }

  Widget _permChip(String label, bool ok) {
    final color = ok ? const Color(0xFF2E9E6B) : const Color(0xFFE08A00);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(ok ? Icons.check_circle : Icons.circle_outlined,
              size: 12, color: color),
          const SizedBox(width: 4),
          Text(label, style: TextStyle(fontSize: 11, color: color)),
        ],
      ),
    );
  }

  Future<void> _open() async {
    setState(() => _busy = true);
    final ok = await PhoneControl.openSettings();
    if (!mounted) return;
    setState(() => _busy = false);
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('打不开系统无障碍设置，请手动进入：系统设置 → 无障碍')),
      );
    }
  }

  Future<void> _grantAll() async {
    setState(() => _busy = true);
    await PermissionGuide.run(context, fromLaunch: false);
    if (!mounted) return;
    setState(() => _busy = false);
    await _refresh();
  }

  Future<void> _openDetails() async {
    setState(() => _busy = true);
    await PhoneControl.openAppDetailsSettings();
    if (!mounted) return;
    setState(() => _busy = false);
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final s = _status;
    final ready = s?.ready == true;
    final enabledOnly = s != null && s.enabled && !s.running;
    final (label, color) = ready
        ? ('已开启', const Color(0xFF2E9E6B))
        : enabledOnly
            ? ('已勾选，等待连接', const Color(0xFFE08A00))
            : ('未开启', scheme.error);
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text('屏幕操作服务',
                      style: TextStyle(
                          fontSize: 13.5, fontWeight: FontWeight.w600)),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(label,
                      style: TextStyle(
                          fontSize: 10.5,
                          color: color,
                          fontWeight: FontWeight.w600)),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              '开启后，助手在你批准每一步操作后，可以看当前屏幕的文字并执行点击、滑动、输入、返回/回桌面、打开 App；不开启不影响聊天。',
              style: TextStyle(
                  fontSize: 11.5, height: 1.55, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            Text(
              '开启路径：系统设置 → 无障碍 → 已下载的服务（或已安装的服务）→「Lumo · 屏幕操作」。\n如果提示「受限设置」无法开启：应用信息 → 右上角 ⋮ → 允许受限设置，再回来开启。',
              style: TextStyle(
                  fontSize: 11,
                  height: 1.55,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.85)),
            ),
            const SizedBox(height: 6),
            Text(
              '提示：要在不同 App 之间连续操作（打开应用 → 点击 → 读屏），请到上方「始终允许的工具」里把 phone_ 开头的工具都勾上；否则每一步都会弹确认面板，切回本 App 确认时前台已经变成本 App，读到的就不是目标 App 的画面。',
              style: TextStyle(
                  fontSize: 11,
                  height: 1.55,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.85)),
            ),
            const SizedBox(height: 12),
            if (_perms != null) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  _permChip('无障碍', _perms!.accessibility),
                  _permChip('悬浮窗', _perms!.overlay),
                  _permChip('后台运行', _perms!.battery),
                  _permChip('通知', _perms!.notifications),
                  _permChip('相册', _perms!.photos),
                ],
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.icon(
                  onPressed: _busy ? null : _grantAll,
                  icon: const Icon(Icons.verified_user_outlined, size: 18),
                  label: const Text('一键开启全部权限'),
                ),
                FilledButton.tonalIcon(
                  onPressed: _busy ? null : _open,
                  icon: const Icon(Icons.accessibility_new_rounded, size: 18),
                  label: Text(ready ? '无障碍设置' : '去开无障碍'),
                ),
                TextButton(
                    onPressed: _busy ? null : _openDetails,
                    child: const Text('应用详情')),
                TextButton(onPressed: _refresh, child: const Text('刷新')),
              ],
            ),
            const Divider(height: 24),
            AnimatedBuilder(
              animation: widget.store,
              builder: (context, _) {
                final on = widget.store.askPermissionsOnLaunch;
                return SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: on,
                  onChanged: (v) => widget.store.setAskPermissionsOnLaunch(v),
                  secondary: Icon(
                    Icons.privacy_tip_outlined,
                    size: 20,
                    color: on ? scheme.primary : scheme.onSurfaceVariant,
                  ),
                  title: const Text('安装/打开 App 时自动索要全部权限',
                      style: TextStyle(fontSize: 13.5)),
                  subtitle: Text(
                    on
                        ? '已开启：启动时自动检查无障碍、悬浮窗、后台运行、通知、相册，缺失时一键连续弹窗补齐（开启「允许受限设置」需按提示手动点一次）'
                        : '已关闭：不再自动提醒，需要时到本页点「一键开启全部权限」',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// 选择「始终允许的工具」：列出全部内置工具（以及已保存在偏好里的其他工具名），
/// 勾选后这些工具被模型调用时不再弹出确认面板。连续操作其他 App 时建议把 phone_* 全部勾上。
Future<void> _editBlockedPackages(BuildContext context, AppStore store) async {
  final c = TextEditingController(text: store.blockedPackagesText);
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('编辑「不碰名单」'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('这些应用的包名会被严格拦截：open 启动或前台处于这些应用时拒绝执行动作。多个用逗号或换行分隔。',
              style: TextStyle(fontSize: 12)),
          const SizedBox(height: 10),
          TextField(
            controller: c,
            minLines: 3,
            maxLines: 6,
            decoration: const InputDecoration(
              border: OutlineInputBorder(),
              hintText: '例如：\ncom.android.packageinstaller\ncom.example.bank',
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消')),
        FilledButton(
            onPressed: () {
              store.setBlockedPackagesText(c.text);
              Navigator.of(ctx).pop();
            },
            child: const Text('保存')),
      ],
    ),
  );
  c.dispose();
}

Future<void> _showToolPicker(BuildContext context, AppStore store) {
  String nameOf(Map<String, dynamic> t) =>
      ((t['function'] as Map)['name'] ?? '').toString();
  final builtinNames = builtinTools.map(nameOf).toList();
  final names = <String>[
    ...builtinNames,
    ...store.autoAllowedTools.where((n) => !builtinNames.contains(n)),
  ];
  return showDialog<void>(
    context: context,
    builder: (ctx) => AnimatedBuilder(
      animation: store,
      builder: (ctx, _) => AlertDialog(
        title: const Text('始终允许的工具'),
        contentPadding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final n in names)
                CheckboxListTile(
                  dense: true,
                  visualDensity: VisualDensity.compact,
                  value: store.autoAllowedTools.contains(n),
                  title: Text(n, style: const TextStyle(fontSize: 13)),
                  subtitle: n.startsWith('phone_')
                      ? const Text('手机屏幕操作（无障碍）',
                          style: TextStyle(fontSize: 10.5))
                      : null,
                  onChanged: (v) {
                    if (v == true) {
                      store.allowToolAlways(n);
                    } else {
                      store.removeAutoAllowed(n);
                    }
                  },
                ),
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('完成'),
          ),
        ],
      ),
    ),
  );
}


/// 「快捷添加 DeepSeek」对话框：只需填 API Key，Base URL 与模型已预置，
/// 保存前调用 /models 做连通性检查并自动挑选模型。
class _DeepSeekQuickAddDialog extends StatefulWidget {
  final AppStore store;
  const _DeepSeekQuickAddDialog({required this.store});

  @override
  State<_DeepSeekQuickAddDialog> createState() => _DeepSeekQuickAddDialogState();
}

class _DeepSeekQuickAddDialogState extends State<_DeepSeekQuickAddDialog> {
  static const String deepSeekBaseUrl = 'https://api.deepseek.com/v1';
  static const List<String> preferredModels = [
    'deepseek-flash',
    'deepseek-chat',
    'deepseek-reasoner',
    'deepseek-v4-pro',
  ];

  final TextEditingController _key = TextEditingController();
  bool _obscure = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  String _uniqueName() {
    bool taken(String n) => widget.store.channels.any((c) => c.name == n);
    if (!taken('DeepSeek')) return 'DeepSeek';
    for (var i = 2; i < 100; i++) {
      final n = 'DeepSeek $i';
      if (!taken(n)) return n;
    }
    return 'DeepSeek ${DateTime.now().millisecondsSinceEpoch}';
  }

  Future<void> _submit() async {
    if (_busy) return;
    final key = _key.text.trim();
    if (key.isEmpty) {
      setState(() => _error = '请填写 DeepSeek API Key（形如 sk-...）');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final channel = ModelChannel(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      name: _uniqueName(),
      baseUrl: deepSeekBaseUrl,
      apiKey: key,
      model: '',
    );
    try {
      final models = await ApiClient.listModels(channel);
      var picked = '';
      for (final m in preferredModels) {
        if (models.contains(m)) {
          picked = m;
          break;
        }
      }
      if (picked.isEmpty && models.isNotEmpty) picked = models.first;
      if (picked.isEmpty) picked = 'deepseek-chat';
      channel.model = picked;
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = describeError(e);
      });
      return;
    }
    widget.store.upsertChannel(channel);
    widget.store.selectChannel(channel.id);
    if (mounted) Navigator.of(context).pop(channel);
  }

  Widget _presetRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 72,
            child: Text(label, style: const TextStyle(fontSize: 11.5)),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontSize: 11.5, fontFamily: 'monospace'),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('快捷添加 DeepSeek',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
      content: SizedBox(
        width: 340,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('只需填入 API Key，其余参数已预置：',
                  style: TextStyle(fontSize: 12.5)),
              const SizedBox(height: 8),
              _presetRow('Base URL', deepSeekBaseUrl),
              _presetRow('模型', '自动选择（优先 deepseek-flash）'),
              _presetRow('渠道名', 'DeepSeek'),
              const SizedBox(height: 12),
              TextField(
                controller: _key,
                autofocus: true,
                obscureText: _obscure,
                keyboardType: TextInputType.visiblePassword,
                decoration: InputDecoration(
                  labelText: 'DeepSeek API Key',
                  hintText: 'sk-...',
                  suffixIcon: IconButton(
                    icon: Icon(
                        _obscure
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                        size: 19),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                ),
                onSubmitted: (_) => _submit(),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(_error!,
                      style: TextStyle(fontSize: 11.5, color: scheme.error)),
                ),
              const SizedBox(height: 10),
              Text(
                '保存前会先拉取一次模型列表做连通性检查；Key 只保存在本机。需要自定义地址或模型请用「添加其他模型渠道」。',
                style: TextStyle(
                    fontSize: 11, height: 1.5, color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
            child: const Text('取消')),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: _busy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('添加并保存'),
        ),
      ],
    );
  }
}

/// 「手表鼠标（腕上触控板）」卡片：开关、手表要打开的地址、光标大小与移动灵敏度。
class _WatchMouseCard extends StatefulWidget {
  const _WatchMouseCard();

  @override
  State<_WatchMouseCard> createState() => _WatchMouseCardState();
}

class _WatchMouseCardState extends State<_WatchMouseCard> {
  WatchMouseStatus? _st;
  bool _busy = false;
  double _sizeDp = 36;
  double _speed = 1.5;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final s = await WatchMouse.status();
    _apply(s);
  }

  void _apply(WatchMouseStatus s) {
    if (!mounted) return;
    setState(() {
      _st = s;
      _sizeDp = s.sizeDp.clamp(20, 72).toDouble();
      _speed = s.speed.clamp(0.4, 4.0).toDouble();
    });
  }

  Future<void> _toggle(bool on) async {
    if (_busy) return;
    setState(() => _busy = true);
    final s = on ? await WatchMouse.start() : await WatchMouse.stop();
    if (!mounted) return;
    _apply(s);
    setState(() => _busy = false);
    if (on && !s.running && s.error.isNotEmpty) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(s.error)));
    }
  }

  Future<void> _openOnBand() async {
    final r = await WatchMouse.openOnBand();
    if (!mounted) return;
    final ok = r['ok'] == true;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
          content: Text(ok
              ? '已请求手环打开「腕上鼠标」，请看手腕'
              : '${r['error'] ?? '打开失败'}')));
    _refresh();
  }

  /// 小米手环（小米手环 9 Pro / Vela 快应用）互联状态区
  Widget _bandSection(ColorScheme scheme, WatchMouseStatus? st) {
    final connected = st?.bandConnected ?? false;
    final installed = st?.bandWearAppInstalled;
    final err = st?.bandError ?? '';
    String desc;
    if (connected) {
      final name = (st?.bandName ?? '').trim();
      desc = '已连接${name.isNotEmpty ? '「$name」' : ''}，手环上的「腕上鼠标」可直接控制光标';
    } else if (installed == false) {
      desc = '已发现手环，但还没装「腕上鼠标」快应用（用 AstroBox 安装 RPK，或小米运动健康→开发者模式安装）';
    } else if (err.isNotEmpty) {
      desc = err;
    } else {
      desc = '未检测到已连接的小米手环：需在本机「小米运动健康」里配对并保持蓝牙连接';
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(connected ? Icons.watch_outlined : Icons.watch_off_outlined,
                size: 17, color: connected ? scheme.primary : scheme.onSurfaceVariant),
            const SizedBox(width: 6),
            Text('小米手环 9 Pro ·「腕上鼠标」快应用',
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurfaceVariant)),
            const Spacer(),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: (connected ? scheme.primary : scheme.outline)
                    .withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(connected ? '已连接' : '未连接',
                  style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: connected ? scheme.primary : scheme.onSurfaceVariant)),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(desc, style: TextStyle(fontSize: 11.5, height: 1.45, color: scheme.onSurfaceVariant)),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _busy ? null : _openOnBand,
            icon: const Icon(Icons.watch_outlined, size: 18),
            label: const Text('在手腕上打开「腕上鼠标」', style: TextStyle(fontSize: 12.5)),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              visualDensity: VisualDensity.compact,
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final st = _st;
    final running = st?.running ?? false;
    return Card(
      child: Column(
        children: [
          SwitchListTile(
            dense: true,
            value: running,
            onChanged: _busy ? null : _toggle,
            secondary: Icon(
              Icons.touch_app_outlined,
              size: 20,
              color: running ? scheme.primary : scheme.onSurfaceVariant,
            ),
            title: const Text('手表鼠标（腕上触控板）',
                style: TextStyle(fontSize: 13.5)),
            subtitle: Text(
              running
                  ? '已开启：小米手环 9 Pro 打开「腕上鼠标」快应用直连；或手表浏览器打开下方地址（滑动=移动光标，轻点=左键，按住=长按）'
                  : '把手机变成被手表遥控的鼠标：小米手环 9 Pro 快应用 / 手表浏览器打开手机给出的网页，就能移动光标、点击、长按、返回',
              style: const TextStyle(fontSize: 11.5),
            ),
          ),
          if (running) ...[
            const Divider(height: 1, indent: 16, endIndent: 16),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
              child: _bandSection(scheme, st),
            ),
            const Divider(height: 1, indent: 16, endIndent: 16),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('手表浏览器打开（需与手机同一 Wi-Fi / 热点）',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurfaceVariant)),
                  const SizedBox(height: 6),
                  if (st != null && st.urls.isNotEmpty)
                    for (final u in st.urls)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: SelectableText(
                          u,
                          style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                              color: scheme.primary),
                        ),
                      )
                  else
                    Text('未获取到局域网 IP：请确认手机已连接 Wi-Fi 或已开热点',
                        style: TextStyle(
                            fontSize: 12, color: scheme.onSurfaceVariant)),
                  const SizedBox(height: 2),
                  Text(
                      '接口：POST /cmd  {op: move|click|longpress|dblclick|scroll|back|home|recents|show|hide}  ·  端口 ${st?.port ?? 18765}',
                      style: TextStyle(
                          fontSize: 10.5, color: scheme.onSurfaceVariant)),
                ],
              ),
            ),
            const Divider(height: 1, indent: 16, endIndent: 16),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
              child: Column(
                children: [
                  Row(
                    children: [
                      const Text('光标大小',
                          style: TextStyle(
                              fontSize: 13, fontWeight: FontWeight.w600)),
                      const Spacer(),
                      Text('${_sizeDp.round()} dp',
                          style: TextStyle(
                              fontSize: 12, color: scheme.onSurfaceVariant)),
                    ],
                  ),
                  Slider(
                    value: _sizeDp.clamp(20, 72).toDouble(),
                    min: 20,
                    max: 72,
                    divisions: 26,
                    label: '${_sizeDp.round()} dp',
                    onChanged: (v) => setState(() => _sizeDp = v),
                    onChangeEnd: (v) async {
                      final s = await WatchMouse.config(sizeDp: v);
                      _apply(s);
                    },
                  ),
                  Row(
                    children: [
                      const Text('移动灵敏度',
                          style: TextStyle(
                              fontSize: 13, fontWeight: FontWeight.w600)),
                      const Spacer(),
                      Text('${_speed.toStringAsFixed(1)}×',
                          style: TextStyle(
                              fontSize: 12, color: scheme.onSurfaceVariant)),
                    ],
                  ),
                  Slider(
                    value: _speed.clamp(0.4, 4.0).toDouble(),
                    min: 0.4,
                    max: 4.0,
                    divisions: 36,
                    label: '${_speed.toStringAsFixed(1)}×',
                    onChanged: (v) => setState(
                        () => _speed = double.parse(v.toStringAsFixed(1))),
                    onChangeEnd: (v) async {
                      final s = await WatchMouse.config(speed: v);
                      _apply(s);
                    },
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _WatchSyncCard extends StatefulWidget {
  final AppStore store;
  const _WatchSyncCard({required this.store});

  @override
  State<_WatchSyncCard> createState() => _WatchSyncCardState();
}

class _WatchSyncCardState extends State<_WatchSyncCard> {
  String _status = '正在检测 AstroBox…';
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    if (!mounted) return;
    setState(() => _status = '正在检测 AstroBox…');
    try {
      final result = await AstroBoxBridge.check();
      if (!mounted) return;
      setState(() {
        _status = result.devices.isEmpty
            ? 'AstroBox 已就绪，暂未检测到已连接手环'
            : '已连接：${result.devices.join('、')}';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _status = '未检测到 AstroBox（需在 AstroBox 安装「Lumo 手环联动」插件）');
    }
  }

  Future<void> _test() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await AstroBoxBridge.sendNotification('Lumo 与手机连接正常。');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('测试通知已交给 AstroBox，请查看手环。')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('发送失败：$e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: widget.store,
      builder: (context, _) {
        final on = widget.store.watchAutoSync;
        return Card(
          child: Column(
            children: [
              SwitchListTile(
                dense: true,
                value: on,
                onChanged: widget.store.setWatchAutoSync,
                secondary: Icon(Icons.watch_outlined,
                    size: 20,
                    color: on ? scheme.primary : scheme.onSurfaceVariant),
                title: const Text('AstroBox 手环消息',
                    style: TextStyle(fontSize: 13.5)),
                subtitle: Text(
                  on
                      ? '已开启：任务完成后的最终回答会同步到手环（专注模式答案也会发到手环）'
                      : '已关闭：不同步到手环',
                  style: const TextStyle(fontSize: 11.5),
                ),
              ),
              const Divider(height: 1, indent: 16, endIndent: 16),
              ListTile(
                dense: true,
                leading: Icon(Icons.sync_outlined,
                    size: 20, color: scheme.onSurfaceVariant),
                title: const Text('AstroBox 连接状态',
                    style: TextStyle(fontSize: 13.5)),
                subtitle: Text(_status, style: const TextStyle(fontSize: 11.5)),
                trailing: TextButton(
                  onPressed: _busy ? null : _test,
                  child: const Text('测试通知'),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: Text(
                  '需在 AstroBox 中启用「Lumo 手环联动」插件。开启后：助手回复、专注模式识题答案会发到手环；手环可暂停/继续专注识别。',
                  style: TextStyle(
                      fontSize: 11.5,
                      height: 1.4,
                      color: scheme.onSurfaceVariant),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}