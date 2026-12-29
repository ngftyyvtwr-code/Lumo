import 'package:material_ui/material_ui.dart';

import '../models.dart';
import '../store.dart';

class SessionDrawer extends StatelessWidget {
  final AppStore store;
  final VoidCallback onNewChat;
  final VoidCallback onOpenSettings;
  final VoidCallback? onOpenMemory;
  final VoidCallback? onOpenSkills;
  final VoidCallback? onOpenWorkBuddy;
  final VoidCallback? onOpenWorkshop;
  final VoidCallback? onOpenHorizon;

  const SessionDrawer({
    super.key,
    required this.store,
    required this.onNewChat,
    required this.onOpenSettings,
    this.onOpenMemory,
    this.onOpenSkills,
    this.onOpenWorkBuddy,
    this.onOpenWorkshop,
    this.onOpenHorizon,
  });

  String _time(DateTime t) {
    final now = DateTime.now();
    final d = now.difference(t);
    if (d.inMinutes < 1) return '刚刚';
    if (d.inMinutes < 60) return '${d.inMinutes} 分钟前';
    if (d.inHours < 24 && now.day == t.day) {
      return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    }
    return '${t.month}-${t.day}';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Drawer(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      child: SafeArea(
        child: AnimatedBuilder(
          animation: store,
          builder: (context, _) {
            final sessions = store.sortedSessions;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
                  child: Row(
                    children: [
                      Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: scheme.primary,
                          borderRadius: BorderRadius.circular(13),
                        ),
                        child: Icon(Icons.auto_awesome,
                            color: scheme.onPrimary, size: 20),
                      ),
                      const SizedBox(width: 10),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('Lumo',
                              style: TextStyle(
                                  fontSize: 16, fontWeight: FontWeight.w700)),
                          Text('Lumo · AI Agent',
                              style: TextStyle(
                                  fontSize: 11,
                                  color: scheme.onSurfaceVariant)),
                        ],
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton.tonalIcon(
                      onPressed: onNewChat,
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('新建对话'),
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 22),
                  child: Text('会话',
                      style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurfaceVariant)),
                ),
                const SizedBox(height: 6),
                Expanded(
                  child: sessions.isEmpty
                      ? Center(
                          child: Text('还没有会话',
                              style: TextStyle(
                                  fontSize: 12.5,
                                  color: scheme.onSurfaceVariant)),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          itemCount: sessions.length,
                          itemBuilder: (context, i) {
                            final s = sessions[i];
                            final active = s.id == store.currentSessionId;
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 2),
                              child: ListTile(
                                dense: true,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                selected: active,
                                selectedTileColor:
                                    scheme.primary.withValues(alpha: 0.09),
                                leading: Icon(
                                  s.pinned
                                      ? Icons.push_pin_rounded
                                      : Icons.chat_bubble_outline_rounded,
                                  size: 17,
                                  color: active
                                      ? scheme.primary
                                      : scheme.onSurfaceVariant,
                                ),
                                title: Text(
                                  s.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: active
                                        ? FontWeight.w600
                                        : FontWeight.w400,
                                  ),
                                ),
                                subtitle: Text(_time(s.updatedAt),
                                    style: TextStyle(
                                        fontSize: 10.5,
                                        color: scheme.onSurfaceVariant)),
                                trailing: IconButton(
                                  icon: Icon(Icons.more_vert_rounded,
                                      size: 18, color: scheme.onSurfaceVariant),
                                  tooltip: '会话操作',
                                  visualDensity: VisualDensity.compact,
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(
                                      minWidth: 32, minHeight: 32),
                                  onPressed: () => _sessionActions(context, s),
                                ),
                                onTap: () {
                                  store.setCurrentSession(s.id);
                                  Navigator.of(context).pop();
                                },
                                onLongPress: () => _sessionActions(context, s),
                              ),
                            );
                          },
                        ),
                ),
                Divider(height: 1, color: scheme.outlineVariant),
                ListTile(
                  dense: true,
                  leading: Icon(Icons.psychology_outlined,
                      size: 19, color: scheme.onSurfaceVariant),
                  title: const Text('记忆', style: TextStyle(fontSize: 14)),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (store.memories.isNotEmpty)
                        Text('${store.memories.length}',
                            style: TextStyle(
                                fontSize: 12, color: scheme.onSurfaceVariant)),
                      const SizedBox(width: 4),
                      Icon(Icons.chevron_right,
                          size: 18, color: scheme.onSurfaceVariant),
                    ],
                  ),
                  onTap: onOpenMemory,
                ),
                ListTile(
                  dense: true,
                  leading:
                      Icon(Icons.bolt_rounded, size: 19, color: scheme.primary),
                  title:
                      const Text('技能宏（本地回放）', style: TextStyle(fontSize: 14)),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (store.skills.isNotEmpty)
                        Text('${store.skills.length}',
                            style: TextStyle(
                                fontSize: 12, color: scheme.onSurfaceVariant)),
                      const SizedBox(width: 4),
                      Icon(Icons.chevron_right,
                          size: 18, color: scheme.onSurfaceVariant),
                    ],
                  ),
                  onTap: onOpenSkills,
                ),
                if (onOpenWorkshop != null)
                  ListTile(
                    dense: true,
                    leading: Icon(Icons.widgets_outlined,
                        size: 19, color: scheme.primary),
                    title: const Text('Pocket 微应用工坊',
                        style: TextStyle(fontSize: 14)),
                    trailing: Icon(Icons.chevron_right,
                        size: 18, color: scheme.onSurfaceVariant),
                    onTap: onOpenWorkshop,
                  ),
                if (onOpenHorizon != null)
                  ListTile(
                    dense: true,
                    leading: Icon(Icons.timeline_rounded,
                        size: 19, color: scheme.primary),
                    title: const Text('长期计划 / 时间轴',
                        style: TextStyle(fontSize: 14)),
                    trailing: Icon(Icons.chevron_right,
                        size: 18, color: scheme.onSurfaceVariant),
                    onTap: onOpenHorizon,
                  ),
                if (onOpenWorkBuddy != null)
                  ListTile(
                    dense: true,
                    leading: Icon(Icons.hub_outlined,
                        size: 19, color: scheme.primary),
                    title: const Text('WorkBuddy 外脑',
                        style: TextStyle(fontSize: 14)),
                    trailing: Icon(Icons.chevron_right,
                        size: 18, color: scheme.onSurfaceVariant),
                    onTap: onOpenWorkBuddy,
                  ),
                ListTile(
                  dense: true,
                  leading: Icon(Icons.settings_outlined,
                      size: 19, color: scheme.onSurfaceVariant),
                  title: const Text('设置', style: TextStyle(fontSize: 14)),
                  trailing: Icon(Icons.chevron_right,
                      size: 18, color: scheme.onSurfaceVariant),
                  onTap: onOpenSettings,
                ),
                const SizedBox(height: 6),
              ],
            );
          },
        ),
      ),
    );
  }

  void _sessionActions(BuildContext context, ChatSession s) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        return SafeArea(
          child: Container(
            margin: const EdgeInsets.all(12),
            padding: const EdgeInsets.symmetric(vertical: 8),
            decoration: BoxDecoration(
              color: scheme.surface,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  leading:
                      const Icon(Icons.drive_file_rename_outline, size: 20),
                  title: const Text('重命名'),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    _showRenameDialog(context, s);
                  },
                ),
                ListTile(
                  leading: Icon(
                    s.pinned ? Icons.push_pin_outlined : Icons.push_pin_rounded,
                    size: 20,
                  ),
                  title: Text(s.pinned ? '取消置顶' : '置顶'),
                  onTap: () {
                    store.togglePin(s);
                    Navigator.of(ctx).pop();
                  },
                ),
                ListTile(
                  leading:
                      Icon(Icons.delete_outline, size: 20, color: scheme.error),
                  title: Text('删除会话', style: TextStyle(color: scheme.error)),
                  onTap: () async {
                    Navigator.of(ctx).pop();
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (dctx) => AlertDialog(
                        title: const Text('删除会话'),
                        content: Text('确定删除「${s.title}」吗？删除后无法恢复。'),
                        actions: [
                          TextButton(
                              onPressed: () => Navigator.of(dctx).pop(false),
                              child: const Text('取消')),
                          FilledButton(
                            style: FilledButton.styleFrom(
                                backgroundColor:
                                    Theme.of(dctx).colorScheme.error,
                                foregroundColor:
                                    Theme.of(dctx).colorScheme.onError),
                            onPressed: () => Navigator.of(dctx).pop(true),
                            child: const Text('删除'),
                          ),
                        ],
                      ),
                    );
                    if (ok != true) return;
                    store.deleteSession(s);
                    if (context.mounted) Navigator.of(context).maybePop();
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _showRenameDialog(BuildContext context, ChatSession s) async {
    final ctrl = TextEditingController(text: s.title);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('重命名会话'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: '输入新的标题'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.of(ctx).pop(ctrl.text),
              child: const Text('保存')),
        ],
      ),
    );
    if (name != null) store.renameSession(s, name);
  }
}
