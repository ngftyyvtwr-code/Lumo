import 'package:flutter/material.dart';

import '../store.dart';

/// 长期记忆管理页：查看 / 手动添加 / 删除 / 清空 / 开关
class MemoryPage extends StatefulWidget {
  final AppStore store;
  const MemoryPage({super.key, required this.store});

  @override
  State<MemoryPage> createState() => _MemoryPageState();
}

class _MemoryPageState extends State<MemoryPage> {
  final TextEditingController _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  String _fmt(int ms) {
    final t = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${t.month}-${t.day} ${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  }

  void _add() {
    final t = _ctrl.text.trim();
    if (t.isEmpty) return;
    widget.store.addMemory(t);
    _ctrl.clear();
    FocusScope.of(context).unfocus();
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final scheme = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: store,
      builder: (context, _) {
        final list = store.memories;
        return Scaffold(
          appBar: AppBar(
            title: Text('长期记忆（${list.length}）'),
            actions: [
              if (list.isNotEmpty)
                IconButton(
                  tooltip: '清空全部记忆',
                  icon: const Icon(Icons.delete_sweep_outlined),
                  onPressed: () async {
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (c) => AlertDialog(
                        title: const Text('清空长期记忆？'),
                        content: const Text('所有已记住的内容都会删除，之后对话不再携带。'),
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
                    if (ok == true) store.clearMemories();
                  },
                ),
            ],
          ),
          body: Column(
            children: [
              SwitchListTile(
                value: store.memoryEnabled,
                onChanged: store.setMemoryEnabled,
                title: const Text('启用长期记忆',
                    style: TextStyle(fontWeight: FontWeight.w600)),
                subtitle: const Text(
                    '开启后，每次对话（含 Skydive DSL 模式）都会自动带上这些记忆；你可以直接对助手说「记住……」让它自己记，也可以在这里手动增删。'),
              ),
              Expanded(
                child: list.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(32),
                          child: Text(
                            '还没有记忆。\n\n直接对助手说：\n「记住我叫小明」\n「记住打牌不要加倍、不要明牌」\n助手会把它存进来，下次新开对话也记得。',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                                color: scheme.onSurfaceVariant, height: 1.6),
                          ),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                        itemCount: list.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 8),
                        itemBuilder: (context, i) {
                          final m = list[i];
                          return Card(
                            elevation: 0,
                            margin: EdgeInsets.zero,
                            child: ListTile(
                              title: Text(m.text,
                                  style: const TextStyle(fontSize: 14.5)),
                              subtitle: Text(_fmt(m.createdAt),
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: scheme.onSurfaceVariant)),
                              trailing: IconButton(
                                icon: Icon(Icons.close,
                                    size: 20, color: scheme.onSurfaceVariant),
                                onPressed: () => store.removeMemory(m.id),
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
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _ctrl,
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
                        onPressed: _add,
                        child: const Text('记下'),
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
}
