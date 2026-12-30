import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';

import '../assistant_turns.dart';
import '../continuity_checkpoint_bundle.dart';
import '../continuity_device_identity.dart';
import '../continuity_lan.dart';
import '../continuity_peer_store.dart';
import '../models.dart';
import '../p2_capsule.dart';
import '../store.dart';
import 'continuity_transfer_dialog.dart';

enum _HandoffMode { wifi, clipboard }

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

  Future<void> _exportToPairedDevice(TaskCheckpoint checkpoint) async {
    final peerStore = EncryptedContinuityPeerKeyStore(
      cipher: const AndroidKeyStoreContinuitySecretCipher(),
    );
    final peers = (await peerStore.trustedPeerIds())
        .where((id) => id.length == 36 && id.startsWith('dev_'))
        .toList();
    if (!mounted) return;
    if (peers.isEmpty) {
      _showMessage('请先在设置 → 跨设备接续中配对可信设备。');
      return;
    }
    final peerId = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('选择接收设备'),
        content: SizedBox(
          width: 360,
          height: 280,
          child: ListView.builder(
            itemCount: peers.length,
            itemBuilder: (context, index) {
              final peer = peers[index];
              return ListTile(
                leading: const Icon(Icons.phone_android),
                title: Text('Lumo 设备 ${peer.substring(peer.length - 6)}'),
                onTap: () => Navigator.of(context).pop(peer),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (peerId == null || !mounted) return;

    var includePreviews = false;
    final hasImages = widget.session.messages.take(checkpoint.messageCount).any(
        (m) =>
            m.role == 'user' &&
            !isAssistantReceipt(m) &&
            (m.images.isNotEmpty || m.handoffPreviews.isNotEmpty));
    final mode = await showDialog<_HandoffMode>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('交给设备 ${peerId.substring(30)}'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
                '“${checkpoint.label}”共 ${checkpoint.messageCount} 条消息，包含对话文字和历史操作结果。加密后 10 分钟内可接续一次。'),
            if (hasImages)
              StatefulBuilder(
                  builder: (_, update) => CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('附带图片预览'),
                        subtitle: const Text('仅含你附加的图片，不含操作截图'),
                        value: includePreviews,
                        onChanged: (v) =>
                            update(() => includePreviews = v == true),
                      )),
            const SizedBox(height: 12),
            const Text('使用同一 Wi-Fi 时，请先在对方的可信设备列表点“接收检查点”。'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(_HandoffMode.clipboard),
            child: const Text('加密并复制'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.of(context).pop(_HandoffMode.wifi),
            icon: const Icon(Icons.wifi, size: 18),
            label: const Text('通过 Wi-Fi 发送'),
          ),
        ],
      ),
    );
    if (mode == null || !mounted) return;
    if (!widget.store.checkpointAvailable(checkpoint)) {
      _showMessage('检查点快照已变化，请先重新保存检查点。');
      return;
    }

    try {
      final key = await peerStore.keyForPeer(peerId);
      if (key == null) throw StateError('peer key unavailable');
      final sourceId = await ContinuityDeviceIdentityStore().currentDeviceId();
      final messages = widget.session.messages
          .take(checkpoint.messageCount)
          .map((m) => ChatMessage.fromJson(m.toJson()))
          .toList(growable: false);
      final issuedAt = DateTime.now();
      final capsule = await ContinuityCheckpointBundleCodec.seal(
        now: issuedAt,
        sourceDeviceId: sourceId,
        targetDeviceId: peerId,
        checkpoint: checkpoint,
        messages: messages,
        pairwiseKey: key,
        includePreviews: includePreviews,
        cipher: AndroidPassphraseCapsuleCipher(),
      );
      Future<bool> canSend() async {
        if (!mounted) return false;
        final currentKey = await peerStore.keyForPeer(peerId);
        if (!mounted ||
            ModalRoute.of(context)?.isCurrent != true ||
            WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed)
          return false;
        if (!listEquals(key, currentKey)) {
          _showMessage('配对关系已变更，请重新选择设备。');
          return false;
        }
        if (!widget.store.checkpointAvailable(checkpoint)) {
          _showMessage('检查点内容发生变化，请重新导出。');
          return false;
        }
        if (!DateTime.now()
            .isBefore(issuedAt.add(const Duration(minutes: 10)))) {
          _showMessage('这份检查点已过期，请重新导出。');
          return false;
        }
        return true;
      }

      if (!await canSend() || !mounted) return;
      if (mode == _HandoffMode.wifi) {
        var manual = false;
        final lan =
            ContinuityLan(localId: sourceId, peerId: peerId, peers: peerStore);
        final sent = await runNearbyTransfer<bool>(context,
            lan: lan,
            receiving: false,
            onManual: () => manual = true,
            start: () async {
              await lan.send(capsule);
              return true;
            });
        if (!mounted) return;
        if (sent == true) {
          _showMessage('对方已收到预览，请在对方手机确认创建会话。');
          return;
        }
        // Retain the same single-use offer if the preview receipt was lost.
        if (!manual || !await canSend() || !mounted) return;
      }
      try {
        await Clipboard.setData(ClipboardData(text: capsule));
      } catch (_) {
        if (mounted) _showMessage('未能复制密文，请检查剪贴板权限。');
        return;
      }
      if (!mounted) return;
      final until = issuedAt.add(const Duration(minutes: 10));
      _showMessage('已复制密文。请在 ${_time(until.millisecondsSinceEpoch)} 前导入所选设备。');
    } on FormatException {
      _showMessage('消息或图片超出限制，请减少内容或取消图片预览。');
    } on ArgumentError {
      _showMessage('检查点无法导出，请减少内容或取消图片预览后重试。');
    } catch (_) {
      _showMessage(
          includePreviews ? '生成预览失败，请尝试只发送文字。' : '加密失败，请确认设备已配对且本机安全存储可用。');
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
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
                                    } else if (action == 'handoff') {
                                      _exportToPairedDevice(checkpoint);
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
                                    PopupMenuItem(
                                        value: 'handoff',
                                        child: Text('加密导出到配对设备')),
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
