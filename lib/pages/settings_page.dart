import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../astrobox_bridge.dart';
import '../models.dart';
import '../model_nexus.dart';
import '../phone_control.dart';
import '../permission_guide.dart';
import '../permission_policy.dart';
import '../store.dart';
import '../tools.dart';
import '../watch_mouse.dart';
import '../widgets/focus_mode_card.dart';
import '../widgets/shizuku_card.dart';
import 'workbuddy_page.dart';
import 'skydive_console.dart';
import 'permission_page.dart';
import 'continuity_pairing_page.dart';

String _channelRouteMeta(ModelChannel channel, AppStore store) {
  final latency = store.lastModelLatencyMs(channel.id);
  return '成本${modelCostLabel(channel.costTier)} · 隐私${modelPrivacyLabel(channel.privacyTier)} · 延迟${latency == null ? '未测' : '$latency ms'}';
}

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
                                  fontSize: 13.5, fontWeight: FontWeight.w600)),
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
                        onChanged: (v) => store
                            .setFontScale(double.parse(v.toStringAsFixed(2))),
                      ),
                    ],
                  ),
                ),
              ),
              _sectionTitle(context, '跨设备接续'),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.devices_other),
                  title: const Text('配对可信设备'),
                  subtitle: const Text('扫码、核对短码并管理已配对设备'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => ContinuityPairingPage(store: store),
                    ),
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
                                    color:
                                        scheme.primary.withValues(alpha: 0.12),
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
                                : '${c.isWorkstation ? '电脑工作站 · ' : ''}${c.model} · ${_channelKeyTail(c)}\n${c.baseUrl}\n${_channelRouteMeta(c, store)}',
                            maxLines: 3,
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
                                builder: (_) => ChannelEditDialog(initial: c),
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
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: () async {
                    final created = await showDialog<ModelChannel>(
                      context: context,
                      builder: (_) =>
                          const ChannelEditDialog(startAsWorkstation: true),
                    );
                    if (created != null) store.upsertChannel(created);
                  },
                  icon: const Icon(Icons.computer_outlined, size: 18),
                  label: const Text('添加电脑工作站'),
                ),
              ),
              const SizedBox(height: 8),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.hub_outlined),
                  title: const Text('WorkBuddy 外脑（界面驱动）'),
                  subtitle:
                      const Text('不接 API，用 WorkBuddy App 自带思考能力；含一键真机测试与设置'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () {
                    Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => WorkBuddyPage(store: store),
                    ));
                  },
                ),
              ),
              _sectionTitle(context, '模型路由与离线备用'),
              Card(
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                      child: DropdownButtonFormField<ModelRoutePolicy>(
                        initialValue:
                            modelRoutePolicyFrom(store.modelRoutePolicy),
                        decoration: const InputDecoration(
                          labelText: '备用渠道排序',
                          helperText: '当前渠道仍是主渠道；此策略只排序自动回退目标。',
                          helperMaxLines: 2,
                        ),
                        items: ModelRoutePolicy.values
                            .map((policy) => DropdownMenuItem(
                                  value: policy,
                                  child: Text(policy.label),
                                ))
                            .toList(),
                        onChanged: (policy) {
                          if (policy != null) {
                            store.setModelRoutePolicy(policy.storageValue);
                          }
                        },
                      ),
                    ),
                    SwitchListTile(
                      dense: true,
                      value: store.autoModelFailover,
                      onChanged: store.setAutoModelFailover,
                      title: const Text('故障时尝试备用渠道',
                          style: TextStyle(fontSize: 13)),
                      subtitle: const Text(
                        '默认关闭。开启后仅对纯文本聊天的超时、限流和服务端故障回退；请求会发送给另一条已配置渠道。工具调用、图片和鉴权错误不回退。',
                        style: TextStyle(fontSize: 11.5, height: 1.4),
                      ),
                    ),
                    const Divider(height: 1, indent: 16, endIndent: 16),
                    SwitchListTile(
                      dense: true,
                      value: store.neuralCacheEnabled,
                      onChanged: store.setNeuralCacheEnabled,
                      title: const Text('本机精确缓存（离线备用）',
                          style: TextStyle(fontSize: 13)),
                      subtitle: const Text(
                        '默认关闭。最多 20 条、保留 10 分钟，仅纯文本请求；只在完整上下文一致时命中。缓存仅在内存中，关闭后清空。',
                        style: TextStyle(fontSize: 11.5, height: 1.4),
                      ),
                    ),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        onPressed: modelResponseCache.clear,
                        icon: const Icon(Icons.delete_outline, size: 17),
                        label: const Text('清空本机缓存'),
                      ),
                    ),
                  ],
                ),
              ),
              _sectionTitle(context, '工具权限'),
              Card(
                child: Column(
                  children: [
                    ListTile(
                      dense: true,
                      onTap: () async {
                        await Navigator.of(context).push(MaterialPageRoute(
                            builder: (_) => PermissionPage(store: store)));
                      },
                      leading: Icon(Icons.verified_user_outlined,
                          size: 20, color: scheme.primary),
                      title: const Text('权限（执行命令、修改文件前要不要先问你）',
                          style: TextStyle(fontSize: 13.5)),
                      subtitle: Text(
                        '新对话默认：${permTitle(store.permissionMode)} · 手机操控确认：${phoneConfirmTitle(store.phoneConfirm)}'
                        ' · 访问手机文件：${store.fileAccessEnabled ? "开" : "关"}',
                        style: const TextStyle(fontSize: 11.5),
                      ),
                      trailing: Icon(Icons.chevron_right_rounded,
                          color: scheme.onSurfaceVariant),
                    ),
                    const Divider(height: 1, indent: 16, endIndent: 16),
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
                      title: const Text('始终允许的工具',
                          style: TextStyle(fontSize: 13.5)),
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
                                      content:
                                          Text('不再自动允许「$t」？之后每次调用这个工具都会先询问你。'),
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
                      subtitle: const Text(
                          '本地输入 DSL v2 直接操作手机（不经过模型），查看快照、digest 与回执',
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
                      onChanged: (v) async {
                        if (!v && store.taskMiniWindowEnabled) {
                          store.setTaskMiniWindowEnabled(false);
                          await PhoneControl.setTaskMiniWindowEnabled(false);
                        }
                        store.setForegroundServiceEnabled(v);
                      },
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
                      value: store.taskMiniWindowEnabled,
                      onChanged: (enabled) async {
                        if (!enabled) {
                          store.setTaskMiniWindowEnabled(false);
                          await PhoneControl.setTaskMiniWindowEnabled(false);
                          return;
                        }
                        if (!store.foregroundServiceEnabled) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('请先开启前台服务保活，再启用任务小窗。'),
                            ),
                          );
                          return;
                        }
                        var hasOverlayPermission =
                            await PhoneControl.overlayPermission();
                        if (!hasOverlayPermission) {
                          final permission = await PhoneControl
                              .requestOverlayPermissionAwait();
                          hasOverlayPermission = permission.overlay;
                        }
                        if (!context.mounted || !hasOverlayPermission) return;
                        store.setTaskMiniWindowEnabled(true);
                        await PhoneControl.setTaskMiniWindowEnabled(true);
                      },
                      secondary:
                          const Icon(Icons.picture_in_picture_alt_rounded),
                      title: const Text('任务小窗'),
                      subtitle: const Text(
                        '单独的 Lumo 悬浮窗，支持拖动、缩放、收起恢复和任务控制。审批时仅显示等待确认。需开启前台保活与系统悬浮窗权限；不代表系统超级岛。',
                      ),
                    ),
                    const Divider(height: 1, indent: 16, endIndent: 16),
                    SwitchListTile(
                      dense: true,
                      value: store.floatingOverlayEnabled,
                      onChanged: (v) async {
                        store.setFloatingOverlayEnabled(v);
                        await PhoneControl.setNativeIslandEnabled(v);
                      },
                      secondary:
                          const Icon(Icons.notifications_active_outlined),
                      title: const Text('小米系统超级岛'),
                      subtitle: const Text(
                          '任务进度、暂停与结果交给系统通知处理。系统决定是否上岛，Lumo 不绘制顶部悬浮窗。'),
                    ),
                    if (store.floatingOverlayEnabled) const _HyperIslandPanel(),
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
              _sectionTitle(context, '手表与手环'),
              const _WatchMouseCard(),
              _sectionTitle(context, '专注模式（识题 → 手环答案）'),
              FocusModeCard(store: store),
              const SizedBox(height: 10),
              _WatchSyncCard(store: store),
              _sectionTitle(context, '深层权限（无线调试 · Shizuku）'),
              const ShizukuCard(),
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
                            color:
                                on ? scheme.primary : scheme.onSurfaceVariant,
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
                      FutureBuilder<String>(
                        future: PhoneControl.versionName,
                        builder: (_, version) => Text(
                            'Lumo ${version.data ?? ''}'.trim(),
                            style: const TextStyle(
                                fontSize: 14, fontWeight: FontWeight.w700)),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '在手机上与 AI 对话、管理模型渠道和审批操作，也可以把回答同步到手环。',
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
                            color:
                                scheme.onSurfaceVariant.withValues(alpha: 0.8)),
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
        content: const Text(
            '开启后，模型调用任何工具（包括点击屏幕、输入文字、打开 App 等手机操作）都会直接执行，不再弹出确认面板。确定开启吗？'),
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

class _HyperIslandPanel extends StatefulWidget {
  const _HyperIslandPanel();
  @override
  State<_HyperIslandPanel> createState() => _HyperIslandPanelState();
}

class _HyperIslandPanelState extends State<_HyperIslandPanel>
    with WidgetsBindingObserver {
  Map<String, dynamic> status = {};
  bool testing = false;
  String receipt = '';
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) refresh();
  }

  Future<void> refresh() async {
    final data = await PhoneControl.hyperIslandStatus();
    if (mounted) setState(() => status = data);
  }

  Future<void> testIsland() async {
    setState(() {
      testing = true;
      receipt = '正在提交系统通知…';
    });
    final data = await PhoneControl.previewHyperIsland(mode: 'nativeTest');
    if (!mounted) return;
    setState(() {
      status = data;
      testing = false;
      receipt = data['active'] == true
          ? '系统已登记测试通知。请查看屏幕顶部，通知栏有记录不代表已上岛。'
          : data['sentOk'] == true
              ? '已发送，尚未查到系统活动通知。'
              : (data['error'] ?? data['modeLabel'] ?? '未能发送测试通知').toString();
    });
  }

  @override
  Widget build(BuildContext context) {
    String state(String k) => status[k] == true ? '开启' : '关闭';
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(status['modeLabel']?.toString() ?? '正在读取系统能力…',
            style: Theme.of(context).textTheme.bodyMedium),
        if (status.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
              "${status['model']} · ${status['os']}\n超级岛特性 ${status['feature']} · 协议 ${status['protocol']} · 焦点权限 ${status['focus']}\n应用通知 ${state('notificationsGranted')} · 任务通知 ${state('control')} · 测试通知 ${state('test')}",
              style: Theme.of(context).textTheme.bodySmall),
        ],
        Wrap(spacing: 6, children: [
          TextButton(
              onPressed:
                  status['canTest'] == true && !testing ? testIsland : null,
              child: const Text('测试系统超级岛')),
          TextButton(
              onPressed: PhoneControl.openAppNotificationSettings,
              child: const Text('通知设置')),
          IconButton(
              onPressed: refresh,
              tooltip: '刷新检测',
              icon: const Icon(Icons.refresh, size: 18)),
        ]),
        if (receipt.isNotEmpty)
          Text(receipt, style: Theme.of(context).textTheme.bodySmall),
      ]),
    );
  }
}

class ChannelEditDialog extends StatefulWidget {
  final ModelChannel? initial;
  final bool startAsWorkstation;
  const ChannelEditDialog({
    super.key,
    this.initial,
    this.startAsWorkstation = false,
  });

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
  late int _costTier = widget.initial?.costTier ?? 1;
  late String _privacyTier = widget.initial?.privacyTier ??
      (widget.startAsWorkstation ? 'local' : inferModelPrivacyTier(''));

  bool _loading = false;
  bool _saving = false;
  bool _obscure = true;
  String? _error;
  String? _ok;
  late String _kind = widget.initial?.kind ??
      (widget.startAsWorkstation ? 'workstation' : 'openai');

  bool get _isWorkBuddyKind => _kind == 'workbuddy_ui';
  bool get _isWorkstation => _kind == 'workstation';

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
        name: _name.text.trim().isEmpty
            ? 'WorkBuddy App（界面驱动）'
            : _name.text.trim(),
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
      kind: _isWorkstation ? 'workstation' : 'openai',
      costTier: _costTier,
      privacyTier: _privacyTier,
    );
  }

  String _hostOf(String url) {
    final t = url.replaceFirst(RegExp(r'^https?://'), '');
    return t.split('/').first.isEmpty ? '新渠道' : t.split('/').first;
  }

  Future<void> _fetchModels() async {
    if (_base.text.trim().isEmpty) {
      setState(() => _error = _isWorkstation
          ? '先填电脑工作站的 HTTPS Base URL'
          : '先填 Base URL，例如 https://api.deepseek.com/v1');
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
                      style:
                          TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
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
    if (c.isWorkstation && !isSecureWorkstationBaseUrl(c.baseUrl)) {
      setState(() => _error = '电脑工作站地址必须使用 HTTPS；仅手机本机回环地址允许 HTTP');
      return;
    }
    if (c.model.isEmpty) {
      setState(() => _error = '模型 ID 不能为空（可先点「拉取模型」）');
      return;
    }
    final init = widget.initial;
    // 编辑时只改了名称/模型、地址和 Key 没动，无需重新探测
    final unchanged =
        init != null && init.baseUrl == c.baseUrl && init.apiKey == c.apiKey;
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
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment<String>(
                      value: 'openai',
                      label: Text('API 渠道', style: TextStyle(fontSize: 10.5)),
                    ),
                    ButtonSegment<String>(
                      value: 'workstation',
                      label: Text('电脑工作站', style: TextStyle(fontSize: 10.5)),
                    ),
                    ButtonSegment<String>(
                      value: 'workbuddy_ui',
                      label:
                          Text('WorkBuddy', style: TextStyle(fontSize: 10.5)),
                    ),
                  ],
                  selected: {_kind},
                  onSelectionChanged: (selection) => setState(() {
                    _kind = selection.first;
                    if (_kind == 'workstation' && widget.initial == null) {
                      _privacyTier = 'local';
                    }
                  }),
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
                  style: TextStyle(
                      fontSize: 12,
                      height: 1.45,
                      color: scheme.onSurfaceVariant),
                ),
              ] else ...[
                if (_isWorkstation) ...[
                  Text(
                    '电脑需运行 OpenAI 兼容推理服务。Lumo 只连接你填写的地址，不扫描局域网；保存时会用 /models 做连通检查。非回环地址需 HTTPS。',
                    style: TextStyle(
                        fontSize: 12,
                        height: 1.45,
                        color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 12),
                ],
                TextField(
                  controller: _base,
                  keyboardType: TextInputType.url,
                  decoration: InputDecoration(
                    labelText: _isWorkstation ? '工作站 Base URL' : 'Base URL',
                    hintText: _isWorkstation
                        ? 'https://电脑地址:端口/v1'
                        : 'https://api.deepseek.com/v1',
                    helperText: _isWorkstation
                        ? '填到 /v1 为止；非回环工作站必须使用 HTTPS。'
                        : '填到 /v1 为止，不要带 /chat/completions',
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
                const SizedBox(height: 12),
                DropdownButtonFormField<int>(
                  initialValue: _costTier,
                  decoration: const InputDecoration(labelText: '成本估计'),
                  items: const [
                    DropdownMenuItem(value: 0, child: Text('低')),
                    DropdownMenuItem(value: 1, child: Text('中')),
                    DropdownMenuItem(value: 2, child: Text('高')),
                  ],
                  onChanged: (value) {
                    if (value != null) setState(() => _costTier = value);
                  },
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: _privacyTier,
                  decoration: const InputDecoration(
                    labelText: '隐私级别',
                    helperText: '请按你对该服务的了解标记；程序不会查询或推断供应商承诺。',
                    helperMaxLines: 2,
                  ),
                  items: const [
                    DropdownMenuItem(value: 'local', child: Text('本机处理')),
                    DropdownMenuItem(value: 'trusted', child: Text('可信服务')),
                    DropdownMenuItem(value: 'cloud', child: Text('普通云端')),
                  ],
                  onChanged: (value) {
                    if (value != null) setState(() => _privacyTier = value);
                  },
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
  bool _refreshing = false;
  Timer? _timer;
  int _seq = -1;
  final List<Timer> _retries = <Timer>[];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    PhoneControl.addAccessibilityListener(_onNativeState);
    _resume();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _cancelRetries();
    PhoneControl.removeAccessibilityListener(_onNativeState);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _resume();
    } else {
      _timer?.cancel();
      _timer = null;
      _cancelRetries();
    }
  }

  void _resume() {
    _timer?.cancel();
    _refresh();
    // 从系统设置返回时，服务绑定可能比 onResume 晚几百毫秒，补几次短延迟刷新兜底
    _cancelRetries();
    for (final ms in const [400, 1000, 2200]) {
      _retries.add(Timer(Duration(milliseconds: ms), _refresh));
    }
    // 轻量轮询 + 原生状态推送双保险：系统开关或服务绑定一变，页面 1 秒内跟上
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _refresh());
  }

  void _cancelRetries() {
    for (final t in _retries) {
      t.cancel();
    }
    _retries.clear();
  }

  /// 原生 onServiceConnected / onUnbind 的实时推送
  void _onNativeState(PhoneControlStatus s) {
    if (!mounted) return;
    if (s.seq > 0 && s.seq < _seq) return; // 丢弃乱序旧状态
    if (s.seq > 0) _seq = s.seq;
    setState(() => _status = s);
    _refresh(skipStatus: true);
  }

  Future<void> _refresh({bool skipStatus = false}) async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      final s = skipStatus ? null : await PhoneControl.status();
      final p = await PhoneControl.permissionStatus();
      if (!mounted) return;
      setState(() {
        if (s != null && (s.seq <= 0 || s.seq >= _seq)) {
          if (s.seq > 0) _seq = s.seq;
          _status = s;
        }
        _perms = p;
      });
    } finally {
      _refreshing = false;
    }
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
    final enabledOnly = s?.waitingBind == true;
    final (label, color) = s == null
        ? ('检测中…', scheme.onSurfaceVariant)
        : ready
            ? ('已开启', const Color(0xFF2E9E6B))
            : enabledOnly
                ? ('已开启，等待连接…', const Color(0xFFE08A00))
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
            if (enabledOnly) ...[
              Text(
                '系统开关已打开，正在等待无障碍服务绑定（通常 1 秒内完成；若长时间停在此状态，请把系统无障碍开关关一次再打开）。',
                style: TextStyle(
                    fontSize: 11.5,
                    height: 1.5,
                    color: const Color(0xFFB36B00),
                    fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
            ],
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
                  _permChip('无障碍', _status?.ready ?? _perms!.accessibility),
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
            onPressed: () => Navigator.of(ctx).pop(), child: const Text('取消')),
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
  State<_DeepSeekQuickAddDialog> createState() =>
      _DeepSeekQuickAddDialogState();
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

class _WatchMouseCardState extends State<_WatchMouseCard>
    with WidgetsBindingObserver {
  WatchMouseStatus? _st;
  bool _busy = false;
  double _sizeDp = 36;
  double _speed = 1.5;
  bool _showCode = false;
  Timer? _timer;
  bool _refreshing = false;
  bool _dragging = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _resume();
  }

  void _resume() {
    _timer?.cancel();
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) {
      _refresh();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _resume();
    } else {
      _timer?.cancel();
      if (_showCode) setState(() => _showCode = false);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_busy || _refreshing || _dragging) return;
    _refreshing = true;
    final s = await WatchMouse.status();
    _refreshing = false;
    if (!_busy && !_dragging && (s.ok || _st == null)) _apply(s);
  }

  Future<void> _allowAstro(bool enabled) async {
    if (_busy) return;
    setState(() => _busy = true);
    final s = await WatchMouse.allowAstroMouse(enabled);
    if (!mounted) return;
    _apply(s);
    setState(() => _busy = false);
    if (enabled && !s.astroMouse) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('请先打开手环上的 Lumo 快应用')));
    }
  }

  Future<void> _cursor(bool visible) async {
    if (_busy) return;
    setState(() => _busy = true);
    final result = await WatchMouse.setVisible(visible);
    if (!mounted) return;
    _apply(result);
    setState(() => _busy = false);
    if (visible && !result.visible) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(result.error.isEmpty ? '请检查无障碍服务' : result.error)));
    }
  }

  void _apply(WatchMouseStatus s) {
    if (!mounted) return;
    setState(() {
      if (!s.running || s.browserCode != _st?.browserCode) _showCode = false;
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
    setState(() => _busy = true);
    final r = await WatchMouse.openOnBand();
    if (!mounted) return;
    setState(() => _busy = false);
    final ok = r['ok'] == true;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
          content: Text(ok ? '已请求手环打开 Lumo，请看手腕' : '${r['error'] ?? '打开失败'}')));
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
                size: 17,
                color: connected ? scheme.primary : scheme.onSurfaceVariant),
            const SizedBox(width: 6),
            Expanded(
                child: Text('小米运动健康直连',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurfaceVariant))),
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
                      color: connected
                          ? scheme.primary
                          : scheme.onSurfaceVariant)),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(desc,
            style: TextStyle(
                fontSize: 11.5, height: 1.45, color: scheme.onSurfaceVariant)),
        if (connected)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _busy ? null : _openOnBand,
              icon: const Icon(Icons.watch_outlined, size: 18),
              label:
                  const Text('在手环上打开 Lumo', style: TextStyle(fontSize: 12.5)),
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                visualDensity: VisualDensity.compact,
              ),
            ),
          )
        else
          Wrap(
            spacing: 4,
            children: [
              TextButton.icon(
                onPressed: _busy ? null : _openMiHealth,
                icon: Icon(
                    err.contains('未安装')
                        ? Icons.download_outlined
                        : Icons.open_in_new,
                    size: 16),
                label: Text(err.contains('未安装') ? '去安装小米运动健康' : '打开小米运动健康',
                    style: const TextStyle(fontSize: 12)),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  visualDensity: VisualDensity.compact,
                ),
              ),
              TextButton.icon(
                onPressed: _busy ? null : _refresh,
                icon: const Icon(Icons.refresh, size: 16),
                label: const Text('重新检测', style: TextStyle(fontSize: 12)),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  visualDensity: VisualDensity.compact,
                ),
              ),
            ],
          ),
      ],
    );
  }

  Future<void> _openMiHealth() async {
    final msg = await WatchMouse.openBandInstallGuide();
    if (!mounted) return;
    if (msg.isNotEmpty) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(msg)));
    }
    _refresh();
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
            title: const Text('手表鼠标（腕上触控板）', style: TextStyle(fontSize: 13.5)),
            subtitle: Text(
              running
                  ? '启动时隐藏光标。移动或点击时显示，闲置 15 秒后自动隐藏。'
                  : '通过手环快应用或同一 Wi-Fi 下的手表浏览器操作手机。',
              style: const TextStyle(fontSize: 11.5),
            ),
          ),
          if (running) ...[
            const Divider(height: 1, indent: 16, endIndent: 16),
            ListTile(
              dense: true,
              leading: Icon(
                  st?.visible == true
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 20),
              title: Text(st?.visible == true ? '光标已显示' : '光标已隐藏'),
              trailing: TextButton(
                onPressed: _busy ? null : () => _cursor(st?.visible != true),
                child: Text(st?.visible == true ? '隐藏光标' : '显示光标'),
              ),
            ),
            const Divider(height: 1, indent: 16, endIndent: 16),
            SwitchListTile(
              dense: true,
              title: const Text('通过 AstroBox 使用腕上鼠标',
                  style: TextStyle(fontSize: 13.5)),
              subtitle: Text(
                  st?.astroMouse == true
                      ? '已允许本次操作，闲置 1 分钟或断开后自动关闭。'
                      : st?.astroConnected != true
                          ? '请先在 AstroBox 中连接手环。'
                          : st?.astroUpdated != true
                              ? '请更新「Lumo 手环联动」插件至 1.3.0。'
                              : st?.astroActive != true
                                  ? '打开手环上的 Lumo 快应用，等待连接。'
                                  : '手环已回应，开启后可用手环控制手机。',
                  style: const TextStyle(fontSize: 11.5)),
              value: st?.astroMouse == true,
              onChanged:
                  !_busy && st?.astroActive == true && st?.astroUpdated == true
                      ? _allowAstro
                      : null,
            ),
            if (st?.bandStarted == true || st?.astroConnected != true)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                child: _bandSection(scheme, st),
              ),
            const Divider(height: 1, indent: 16, endIndent: 16),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('手表浏览器（与手机连接同一 Wi-Fi）',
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
                  TextButton.icon(
                    onPressed: st == null || st.browserCode.isEmpty
                        ? null
                        : () => setState(() => _showCode = !_showCode),
                    icon: Icon(
                        _showCode
                            ? Icons.visibility_off_outlined
                            : Icons.lock_outline,
                        size: 16),
                    label: Text(
                        _showCode ? '本次配对码  ${st?.browserCode}' : '查看浏览器配对码'),
                  ),
                  const Text('打开上方地址并输入配对码。重启服务后配对码会更新。',
                      style: TextStyle(fontSize: 11.5)),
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
                    onChangeStart: (_) => _dragging = true,
                    onChangeEnd: (v) async {
                      _dragging = false;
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
                    onChangeStart: (_) => _dragging = true,
                    onChangeEnd: (v) async {
                      _dragging = false;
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

class _WatchSyncCardState extends State<_WatchSyncCard>
    with WidgetsBindingObserver {
  bool _connected = false;
  String _status = '正在检测 AstroBox…';

  Future<void> _openBridge() async {
    final result = await PhoneControl.openVerified('moe.astralsight.astrobox');
    if (mounted && result['ok'] != true) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(result['error']?.toString() ?? '请手动打开 AstroBox')));
    }
  }

  bool _busy = false;
  bool _checking = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _resume();
  }

  void _resume() {
    _timer?.cancel();
    _check();
    _timer = Timer.periodic(const Duration(seconds: 4), (_) => _check());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _resume();
    } else {
      _timer?.cancel();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _check() async {
    if (!mounted || _checking) return;
    setState(() => _checking = true);
    try {
      final result = await AstroBoxBridge.check();
      if (mounted)
        setState(() {
          _connected = result.devices.isNotEmpty;
          _status = result.label;
        });
    } catch (e) {
      if (mounted)
        setState(() {
          _connected = false;
          _status = '$e';
        });
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _test() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await AstroBoxBridge.sendNotification('这是一条来自 Lumo 的手环测试通知。');
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('已交给 AstroBox，请在手环上确认。')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('发送未确认 · $e')));
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        _check();
      }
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
                  on ? '同步助手回复和专注模式答案' : '自动同步已关闭，专注模式暂不识别',
                  style: const TextStyle(fontSize: 11.5),
                ),
              ),
              const Divider(height: 1, indent: 16, endIndent: 16),
              ListTile(
                dense: true,
                leading: IconButton(
                    tooltip: '刷新连接',
                    onPressed: _checking ? null : _check,
                    icon:
                        Icon(_checking ? Icons.sync : Icons.refresh, size: 20)),
                title: const Text('AstroBox 连接状态',
                    style: TextStyle(fontSize: 13.5)),
                subtitle: Text(_status, style: const TextStyle(fontSize: 11.5)),
                isThreeLine: true,
                trailing: TextButton(
                  style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      minimumSize: const Size(40, 42)),
                  onPressed: _busy ? null : (_connected ? _test : _openBridge),
                  child: Text(_connected ? '测试通知' : '打开 AstroBox'),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: Text(
                  [
                    '在 AstroBox 中启用「Lumo 手环联动」插件。打开手环快应用后，可暂停或继续专注模式。',
                    if (AstroBoxBridge.lastDelivery.isNotEmpty)
                      AstroBoxBridge.lastDelivery,
                  ].join('\n'),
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
