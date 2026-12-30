import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../continuity_import.dart';
import '../continuity_replay_guard.dart';
import '../continuity_device_identity.dart';
import '../continuity_peer_store.dart';
import '../p2_capsule.dart';
import '../store.dart';

class ContinuityCheckpointImportPage extends StatefulWidget {
  final AppStore store;
  final ContinuityImport? received;
  final String? expectedPeer;

  const ContinuityCheckpointImportPage({
    super.key,
    required this.store,
    this.received,
    this.expectedPeer,
  });

  @override
  State<ContinuityCheckpointImportPage> createState() =>
      _ContinuityCheckpointImportPageState();
}

class _ContinuityCheckpointImportPageState
    extends State<ContinuityCheckpointImportPage> {
  final _controller = TextEditingController();
  final _peerStore = EncryptedContinuityPeerKeyStore(
    cipher: const AndroidKeyStoreContinuitySecretCipher(),
  );
  ContinuityImport? _preview;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _preview = widget.received;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _pasteClipboard() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final data = await Clipboard.getData('text/plain');
      if (!mounted) return;
      final text = data?.text;
      if (text == null || text.trim().isEmpty) {
        _showError('剪贴板中没有加密检查点。');
        return;
      }
      setState(() {
        _controller.text = text.trim();
        _error = null;
        _preview = null;
      });
    } catch (_) {
      _showError('无法读取剪贴板，请粘贴加密检查点。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _inspect() async {
    if (_busy) return;
    final capsule = _controller.text.trim();
    if (capsule.isEmpty) {
      _showError('请粘贴加密检查点。');
      return;
    }
    setState(() {
      _busy = true;
      _preview = null;
      _error = null;
    });
    try {
      final peers = await _peerStore.trustedPeerIds();
      final localId = await ContinuityDeviceIdentityStore().currentDeviceId();
      for (final peerId in peers) {
        if (widget.expectedPeer != null && peerId != widget.expectedPeer)
          continue;
        final preview = await ContinuityImport.preview(
          capsule: capsule,
          localId: localId,
          peerId: peerId,
          peers: _peerStore,
          cipher: AndroidPassphraseCapsuleCipher(),
        );
        if (!mounted) return;
        if (preview != null) {
          setState(() => _preview = preview);
          return;
        }
      }
      _showError('无法验证或已过期。请从配对设备的新版 Lumo 重新导出，10 分钟内完成接续。');
    } catch (_) {
      _showError('无法读取可信设备密钥或本机设备标识。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restore() async {
    final preview = _preview;
    if (preview == null || _busy) return;
    final bundle = preview.bundle;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('建立接续会话？'),
        content: Text(
          '将“${bundle.label}”中的 ${bundle.messages.length} 条消息保存为只读会话并打开。原会话保留，历史操作不会重放。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('创建新会话'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || _preview != preview) return;

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final outcome = await preview.restore(
        confirmed: true,
        store: widget.store,
        localId: await ContinuityDeviceIdentityStore().currentDeviceId(),
        replayGuard: PersistentContinuityReplayGuard(),
      );
      if (!mounted) return;
      if (outcome != HandoffResult.saved) {
        _preview = null;
        _showError(switch (outcome) {
          HandoffResult.writeFailed => '本机保存失败，请检查存储空间后重新导出。',
          HandoffResult.alreadyUsed => '该接续已使用或无法登记，请重新导出。',
          _ => '配对已更改或接续已过期，请重新导出。',
        });
        return;
      }
      Navigator.of(context).popUntil((route) => route.isFirst);
    } catch (_) {
      _showError('接续会话未能保存，请重试。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showError(String message) {
    if (!mounted) return;
    setState(() {
      _error = message;
    });
  }

  @override
  Widget build(BuildContext context) {
    final bundle = _preview?.bundle;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('导入加密检查点')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
        children: [
          if (widget.received == null) ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  widget.expectedPeer == null
                      ? '请在发送方导出后 10 分钟内完成接续。每份加密检查点只能导入一次。'
                      : '仅接收设备 ${widget.expectedPeer!.substring(30)} 的加密检查点。请在导出后 10 分钟内完成接续，每份只能导入一次。',
                  style: theme.textTheme.bodyMedium,
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _controller,
              readOnly: _busy,
              onChanged: (_) => setState(() {
                _preview = null;
                _error = null;
              }),
              minLines: 6,
              maxLines: 12,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                labelText: '加密检查点',
                hintText: '粘贴 lumo-capsule-v1: 开头的密文',
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _busy ? null : _pasteClipboard,
              icon: const Icon(Icons.content_paste),
              label: const Text('从剪贴板粘贴'),
            ),
            FilledButton.icon(
              onPressed: _busy ? null : _inspect,
              icon: _busy
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.lock_open),
              label: const Text('验证并预览'),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 10),
            Card(
              color: theme.colorScheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Text(
                  _error!,
                  style: TextStyle(color: theme.colorScheme.onErrorContainer),
                ),
              ),
            ),
          ],
          if (bundle != null) ...[
            const SizedBox(height: 14),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(bundle.title, style: theme.textTheme.titleMedium),
                    const SizedBox(height: 6),
                    Text('检查点：${bundle.label}'),
                    Text('消息数：${bundle.messages.length}'),
                    Text('来源设备尾号 ${bundle.sourceDeviceId.substring(30)}'),
                    Text(
                        '图片预览 ${bundle.messages.fold<int>(0, (n, m) => n + m.handoffPreviews.length)} 张'),
                    const SizedBox(height: 8),
                    const Text(
                      '新会话使用只读权限。图片预览仅供查看，历史操作不会执行。',
                    ),
                    const SizedBox(height: 14),
                    FilledButton(
                      onPressed: _busy ? null : _restore,
                      child: const Text('创建接续会话副本'),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
