import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../memory_vault.dart';
import '../store.dart';

/// Local memory management: encrypted storage, layers, conservative compaction,
/// user initiated export, deletion and the injection toggle.
class MemoryPage extends StatefulWidget {
  final AppStore store;
  const MemoryPage({super.key, required this.store});

  @override
  State<MemoryPage> createState() => _MemoryPageState();
}

class _MemoryPageState extends State<MemoryPage> {
  final TextEditingController _ctrl = TextEditingController();
  String _selectedLayer = 'all';
  String _addLayer = 'profile';
  bool _saving = false;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  String _fmt(int ms) {
    final t = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${t.month}-${t.day} ${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  }

  Future<void> _add() async {
    final t = _ctrl.text.trim();
    if (t.isEmpty || _saving) return;
    setState(() => _saving = true);
    final ok = await widget.store.addMemory(t, layer: _addLayer);
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) {
      _ctrl.clear();
      FocusScope.of(context).unfocus();
    } else {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('未保存：加密存储不可用，现有内容没有被覆盖。'),
      ));
    }
  }

  Future<void> _export() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('导出记忆？'),
        content: const Text('将可读 JSON 复制到系统剪贴板。剪贴板内容可被系统中的其他应用读取。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(c).pop(false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.of(c).pop(true),
              child: const Text('复制导出')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await Clipboard.setData(
        ClipboardData(text: widget.store.exportMemoriesJson()));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('记忆 JSON 已复制到剪贴板。')),
    );
  }

  Future<void> _compact() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('压缩本地记忆？'),
        content: const Text('只会统一空白并移除内容完全重复的条目，不调用模型，也不改写语义。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(c).pop(false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.of(c).pop(true),
              child: const Text('压缩')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final removed = await widget.store.compactMemories();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(
          removed == null ? '压缩失败：加密存储不可用。' : '压缩完成，移除 $removed 条重复或空白记忆。'),
    ));
  }

  Future<void> _clear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('清空长期记忆？'),
        content: const Text('所有本机记忆和无法解锁的加密记忆都会删除，之后对话不再携带。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(c).pop(false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.of(c).pop(true),
              child: const Text('清空')),
        ],
      ),
    );
    if (ok == true) await widget.store.clearMemories();
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final scheme = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: store,
      builder: (context, _) {
        final all = store.memories;
        final list = _selectedLayer == 'all'
            ? all
            : all.where((m) => m.layer == _selectedLayer).toList();
        return Scaffold(
          appBar: AppBar(
            title: Text('记忆库（${all.length}）'),
            actions: [
              IconButton(
                tooltip: '本地去重压缩',
                icon: const Icon(Icons.compress_outlined),
                onPressed:
                    all.isEmpty || store.memoryVaultLocked ? null : _compact,
              ),
              IconButton(
                tooltip: '导出 JSON',
                icon: const Icon(Icons.ios_share_outlined),
                onPressed:
                    all.isEmpty || store.memoryVaultLocked ? null : _export,
              ),
              if (all.isNotEmpty ||
                  store.memoryVaultLocked ||
                  store.memoryUsesLegacyPlaintext)
                IconButton(
                  tooltip: '清空全部记忆',
                  icon: const Icon(Icons.delete_sweep_outlined),
                  onPressed: _clear,
                ),
            ],
          ),
          body: Column(
            children: [
              _storageStatus(scheme, store),
              SwitchListTile(
                value: store.memoryEnabled,
                onChanged: store.setMemoryEnabled,
                title: const Text('启用长期记忆',
                    style: TextStyle(fontWeight: FontWeight.w600)),
                subtitle: const Text('开启后，对话会按记忆分层携带本机保存的内容。'),
              ),
              SizedBox(
                height: 46,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  children: [
                    _layerChip('all', '全部', all.length),
                    for (final entry in memoryLayerLabels.entries)
                      _layerChip(entry.key, entry.value,
                          all.where((m) => m.layer == entry.key).length),
                  ],
                ),
              ),
              Expanded(
                child: store.memoryVaultLocked
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(28),
                          child: Text(
                            '记忆库暂时无法解锁。加密内容仍保留在本机；只有原密钥仍可用时才能读取，确认后可清空无法解锁的内容。',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                                color: scheme.onSurfaceVariant, height: 1.5),
                          ),
                        ),
                      )
                    : list.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(32),
                              child: Text(
                                '当前分层还没有记忆。\n\n可以在下方添加，或对助手说“记住……”让它保存。',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                    color: scheme.onSurfaceVariant,
                                    height: 1.6),
                              ),
                            ),
                          )
                        : ListView.separated(
                            padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                            itemCount: list.length,
                            separatorBuilder: (_, __) =>
                                const SizedBox(height: 8),
                            itemBuilder: (context, i) {
                              final m = list[i];
                              return Card(
                                elevation: 0,
                                margin: EdgeInsets.zero,
                                child: ListTile(
                                  title: Text(m.text,
                                      style: const TextStyle(fontSize: 14.5)),
                                  subtitle: Text(
                                    '${memoryLayerLabels[m.layer] ?? '资料'} · ${_fmt(m.createdAt)}',
                                    style: TextStyle(
                                        fontSize: 12,
                                        color: scheme.onSurfaceVariant),
                                  ),
                                  trailing: PopupMenuButton<String>(
                                    tooltip: '管理记忆',
                                    onSelected: (value) async {
                                      if (value == 'delete') {
                                        await store.removeMemory(m.id);
                                      } else if (value.startsWith('move:')) {
                                        await store.moveMemory(
                                            m.id, value.substring(5));
                                      }
                                    },
                                    itemBuilder: (context) => [
                                      const PopupMenuItem<String>(
                                        enabled: false,
                                        child: Text('移动到分层'),
                                      ),
                                      for (final entry
                                          in memoryLayerLabels.entries)
                                        PopupMenuItem<String>(
                                          value: 'move:${entry.key}',
                                          child: Text(entry.value),
                                        ),
                                      const PopupMenuDivider(),
                                      const PopupMenuItem<String>(
                                        value: 'delete',
                                        child: Text('删除'),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
              ),
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          Text('保存到',
                              style: TextStyle(color: scheme.onSurfaceVariant)),
                          const SizedBox(width: 8),
                          DropdownButton<String>(
                            value: _addLayer,
                            onChanged: store.memoryVaultLocked ||
                                    store.memoryUsesLegacyPlaintext ||
                                    _saving
                                ? null
                                : (value) => setState(
                                    () => _addLayer = value ?? 'profile'),
                            items: [
                              for (final entry in memoryLayerLabels.entries)
                                DropdownMenuItem(
                                    value: entry.key, child: Text(entry.value)),
                            ],
                          ),
                        ],
                      ),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _ctrl,
                              enabled: !store.memoryVaultLocked &&
                                  !store.memoryUsesLegacyPlaintext &&
                                  !_saving,
                              onSubmitted: (_) => _add(),
                              decoration: const InputDecoration(
                                hintText: '手动添加一条记忆…',
                                border: OutlineInputBorder(),
                                isDense: true,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton(
                            onPressed: store.memoryVaultLocked ||
                                    store.memoryUsesLegacyPlaintext ||
                                    _saving
                                ? null
                                : _add,
                            child: Text(_saving ? '加密中…' : '记下'),
                          ),
                        ],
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

  Widget _layerChip(String key, String label, int count) => Padding(
        padding: const EdgeInsets.only(right: 6),
        child: ChoiceChip(
          label: Text('$label $count'),
          selected: _selectedLayer == key,
          onSelected: (_) => setState(() => _selectedLayer = key),
        ),
      );

  Widget _storageStatus(ColorScheme scheme, AppStore store) {
    final locked = store.memoryVaultLocked;
    final legacy = store.memoryUsesLegacyPlaintext;
    final color = locked
        ? scheme.errorContainer
        : legacy
            ? scheme.tertiaryContainer
            : scheme.secondaryContainer;
    final textColor = locked
        ? scheme.onErrorContainer
        : legacy
            ? scheme.onTertiaryContainer
            : scheme.onSecondaryContainer;
    final text = locked
        ? '加密记忆暂时无法解锁；数据仍保留在本机。'
        : legacy
            ? '发现旧版明文记忆，当前设备未能加密迁移。旧内容保留；新增和改层暂不可用，删除仍可用。'
            : '本机加密已启用：记忆内容通过 Android Keystore AES-GCM 加密存储。';
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      padding: const EdgeInsets.all(12),
      decoration:
          BoxDecoration(color: color, borderRadius: BorderRadius.circular(14)),
      child: Row(
        children: [
          Icon(locked ? Icons.lock_outline : Icons.shield_outlined,
              color: textColor),
          const SizedBox(width: 10),
          Expanded(
              child: Text(text,
                  style: TextStyle(color: textColor, fontSize: 12.5))),
        ],
      ),
    );
  }
}
