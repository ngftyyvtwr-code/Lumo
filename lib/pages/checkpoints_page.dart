import 'package:material_ui/material_ui.dart';

import '../models.dart';
import '../store.dart';

/// Version history for one local chat task. Replay is read-only; restore opens
/// an independent branch and does not repeat external tool actions.
class CheckpointsPage extends StatefulWidget {
  final AppStore store;
  final ChatSession session;

  const CheckpointsPage({
    super.key,
    required this.store,
    required this.session,
  });

  @override
  State<CheckpointsPage> createState() => _CheckpointsPageState();
}

class _CheckpointsPageState extends State<CheckpointsPage> {
  String _time(int millis) {
    final t = DateTime.fromMillisecondsSinceEpoch(millis);
    return '${t.month}-${t.day} ${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  }

  Future<void> _create() async {
    final label = await showDialog<String>(
      context: context,
      builder: (_) => const _CheckpointLabelDialog(),
    );
    if (label == null || !mounted) return;
    final checkpoint = widget.store.createCheckpoint(
      widget.session,
      label: label,
    );
    if (checkpoint == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('消息仍在生成，等任务停止后再保存检查点。')),
      );
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已保存版本 v${checkpoint.version}。')),
    );
  }

  Future<void> _replay(TaskCheckpoint checkpoint) async {
    final restore = await Navigator.of(context).push<TaskCheckpoint>(
      MaterialPageRoute(
        builder: (_) => CheckpointReplayPage(
          store: widget.store,
          checkpoint: checkpoint,
        ),
      ),
    );
    if (restore != null && mounted) await _restore(restore);
  }

  Future<void> _restore(TaskCheckpoint checkpoint) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('恢复到 v${checkpoint.version}？'),
        content: const Text(
          '会创建一个独立会话分支，原会话保留。已执行的手机操作、网络请求和其他外部动作不会撤销或重放。',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(c).pop(false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.of(c).pop(true),
              child: const Text('创建恢复分支')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final restored = widget.store.restoreCheckpoint(checkpoint);
    if (restored == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('检查点不可用：原消息已被清除或修改。')),
      );
      return;
    }
    Navigator.of(context).pop(restored);
  }

  Future<void> _delete(TaskCheckpoint checkpoint) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('删除检查点？'),
        content: const Text('只删除这个恢复点，不会删除原会话内容。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(c).pop(false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.of(c).pop(true),
              child: const Text('删除')),
        ],
      ),
    );
    if (ok == true) widget.store.removeCheckpoint(checkpoint.id);
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: widget.store,
        builder: (context, _) {
          final checkpoints =
              widget.store.checkpointsForSession(widget.session.id);
          return Scaffold(
            appBar: AppBar(
              title: const Text('任务版本 / 检查点'),
              actions: [
                IconButton(
                  tooltip: '创建检查点',
                  onPressed: _create,
                  icon: const Icon(Icons.add_circle_outline),
                ),
              ],
            ),
            body: Column(
              children: [
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.secondaryContainer,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: const Text(
                    '检查点记录当前对话版本。回放只读；恢复会建立新分支，保留原会话。手机或网络上的已执行操作不会被撤销。',
                    style: TextStyle(fontSize: 12.5, height: 1.4),
                  ),
                ),
                Expanded(
                  child: checkpoints.isEmpty
                      ? const Center(
                          child: Text('还没有版本。\n点击右上角保存当前任务检查点。',
                              textAlign: TextAlign.center),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                          itemCount: checkpoints.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 8),
                          itemBuilder: (context, index) {
                            final checkpoint = checkpoints[index];
                            final available =
                                widget.store.checkpointAvailable(checkpoint);
                            return Card(
                              elevation: 0,
                              margin: EdgeInsets.zero,
                              child: ListTile(
                                leading: CircleAvatar(
                                  child: Text('v${checkpoint.version}'),
                                ),
                                title: Text(checkpoint.label),
                                subtitle: Text(
                                  '${_time(checkpoint.createdAt)} · ${checkpoint.messageCount} 条消息${available ? '' : ' · 快照不可用'}',
                                ),
                                onTap: available
                                    ? () => _replay(checkpoint)
                                    : null,
                                trailing: PopupMenuButton<String>(
                                  enabled: available,
                                  tooltip: '检查点操作',
                                  onSelected: (action) {
                                    if (action == 'replay') {
                                      _replay(checkpoint);
                                    } else if (action == 'restore') {
                                      _restore(checkpoint);
                                    } else if (action == 'delete') {
                                      _delete(checkpoint);
                                    }
                                  },
                                  itemBuilder: (_) => const [
                                    PopupMenuItem(
                                        value: 'replay', child: Text('回放快照')),
                                    PopupMenuItem(
                                        value: 'restore',
                                        child: Text('恢复为新分支')),
                                    PopupMenuDivider(),
                                    PopupMenuItem(
                                        value: 'delete', child: Text('删除检查点')),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          );
        },
      );
}

class _CheckpointLabelDialog extends StatefulWidget {
  const _CheckpointLabelDialog();

  @override
  State<_CheckpointLabelDialog> createState() => _CheckpointLabelDialogState();
}

class _CheckpointLabelDialogState extends State<_CheckpointLabelDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('创建任务检查点'),
        content: TextField(
          controller: _controller,
          autofocus: true,
          maxLength: 80,
          decoration: const InputDecoration(
            labelText: '版本说明',
            hintText: '例如：方案确认前',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(_controller.text.trim()),
            child: const Text('保存'),
          ),
        ],
      );
}

class CheckpointReplayPage extends StatelessWidget {
  final AppStore store;
  final TaskCheckpoint checkpoint;

  const CheckpointReplayPage({
    super.key,
    required this.store,
    required this.checkpoint,
  });

  @override
  Widget build(BuildContext context) {
    final source = store.sessionById(checkpoint.sessionId);
    final available = source != null && store.checkpointAvailable(checkpoint);
    final messages = available
        ? source.messages.take(checkpoint.messageCount).toList()
        : const <ChatMessage>[];
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text('回放 · v${checkpoint.version}'),
      ),
      bottomNavigationBar: !available
          ? null
          : SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: () => Navigator.of(context).pop(checkpoint),
                    icon: const Icon(Icons.restore_rounded),
                    label: const Text('恢复此版本为新分支'),
                  ),
                ),
              ),
            ),
      body: !available
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(28),
                child: Text(
                  '原会话已被清除或检查点之前的消息发生变化，无法可靠回放。',
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '${checkpoint.sessionTitle} · ${checkpoint.label} · ${messages.length} 条消息',
                      style: TextStyle(color: scheme.onSurfaceVariant),
                    ),
                  ),
                ),
                Expanded(
                  child: ListView.separated(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                    itemCount: messages.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 6),
                    itemBuilder: (context, index) {
                      final message = messages[index];
                      final role = switch (message.role) {
                        'user' => '用户',
                        'assistant' => 'Lumo',
                        'tool' => '工具',
                        _ => message.role,
                      };
                      final parts = <String>[];
                      if (message.content.trim().isNotEmpty) {
                        parts.add(message.content);
                      }
                      if (message.toolCall != null) {
                        parts.add(
                          '调用 ${message.toolCall!.name}\n${message.toolCall!.prettyArgs}',
                        );
                      }
                      if (message.toolResult?.trim().isNotEmpty == true) {
                        parts.add('工具结果：\n${message.toolResult}');
                      }
                      if (message.images.isNotEmpty) {
                        parts.add('[${message.images.length} 张附件图片]');
                      }
                      final content =
                          parts.isEmpty ? '（空消息）' : parts.join('\n\n');
                      return Card(
                        elevation: 0,
                        margin: EdgeInsets.zero,
                        child: ListTile(
                          title: Text(role,
                              style: const TextStyle(
                                  fontSize: 12, fontWeight: FontWeight.w600)),
                          subtitle: SelectableText(
                            '${message.time.month}-${message.time.day} '
                            '${message.time.hour.toString().padLeft(2, '0')}:${message.time.minute.toString().padLeft(2, '0')}\n$content',
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
    );
  }
}
