import 'dart:io';

import 'package:flutter/material.dart';

import '../skills.dart';
import '../skydive/dsl.dart';
import '../skydive/executor.dart';
import '../skydive/safety.dart';
import '../store.dart';

/// 手机技能宏管理页：查看、新建、编辑、启停、参数回放与免模型自检。
class SkillsPage extends StatefulWidget {
  final AppStore store;
  const SkillsPage({super.key, required this.store});

  @override
  State<SkillsPage> createState() => _SkillsPageState();
}

class _SkillsPageState extends State<SkillsPage> {
  AppStore get store => widget.store;

  bool _running = false;
  bool _cancelRun = false;
  String? _lastLabel;
  bool? _lastOk;
  String _lastSummary = '';
  List<String> _lastSteps = const [];
  Map<String, dynamic>? _lastShot;

  Future<bool> _confirmAction(DslAction action, SafetyDecision safety) async {
    if (!mounted) return false;
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text('技能步骤确认（${safety.level}）'),
        content: Text('${action.verb} ${action.text ?? action.keyName ?? action.selector?.display ?? ''}\n\n风险：${safety.reason}'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('拒绝')),
          FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('允许一次')),
        ],
      ),
    );
    return ok == true;
  }

  Future<bool> _askPage(String q, int ttl) async {
    if (!mounted) return false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('技能提问'),
        content: Text(q),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('好')),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _runSkill(SkillItem sk) async {
    if (_running) return;
    var callArgs = <String, String>{};
    if (sk.params.isNotEmpty) {
      final filled = await _showParamDialog(sk);
      if (filled == null) return;
      callArgs = filled;
    }
    DslBatch batch;
    try {
      batch = renderSkillBatch(sk, callArgs);
    } on FormatException catch (e) {
      _snack(e.message);
      return;
    }
    await _executeBatch('技能「${sk.title}」', batch, skillId: sk.id);
  }

  Future<Map<String, String>?> _showParamDialog(SkillItem sk) {
    final ctrls = <String, TextEditingController>{
      for (final e in sk.params.entries) e.key: TextEditingController(text: e.value),
    };
    return showDialog<Map<String, String>>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('填写「${sk.title}」参数'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final e in ctrls.entries)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: TextField(
                    controller: e.value,
                    decoration: InputDecoration(
                      labelText: e.key,
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.of(ctx).pop({
                    for (final e in ctrls.entries) e.key: e.value.text.trim(),
                  }),
              child: const Text('开始回放')),
        ],
      ),
    );
  }

  Future<void> _selfTest() async {
    if (_running) return;
    DslBatch batch;
    try {
      batch = DslParser.parse('wait 150 ; shot ttl=4000 ; noop');
    } catch (e) {
      _snack('自检脚本解析失败：$e');
      return;
    }
    await _executeBatch('本地回放自检（不点屏·纯截图）', batch);
  }

  Future<void> _executeBatch(String label, DslBatch batch,
      {String? skillId}) async {
    setState(() {
      _running = true;
      _cancelRun = false;
      _lastLabel = label;
      _lastOk = null;
      _lastSummary = '正在本地连续回放…';
      _lastSteps = const [];
      _lastShot = null;
    });
    final sw = Stopwatch()..start();
    try {
      final exec = DslExecutor(
        autoApproveAll: store.autoApproveAllTools,
        confirm: _confirmAction,
        ask: _askPage,
        addMemory: (t) => store.addMemory(t),
        removeMemoryByKeyword: (k) => store.removeMemoriesByKeyword(k),
        shouldStop: () => _cancelRun || !mounted || sw.elapsedMilliseconds > 90000,
        onProgress: (s) {
          if (!mounted) return;
          setState(() => _lastSummary = '回放中：$s');
        },
      );
      final res = await exec.submit(batch,
          id: 'pg_skill_${DateTime.now().millisecondsSinceEpoch}');
      final ok = res.acks.isNotEmpty &&
          res.acks.every((a) => a.isOk) &&
          res.acks.length == batch.actions.length;
      final steps = <String>[
        for (var i = 0; i < res.acks.length && i < batch.actions.length; i++)
          '${i + 1}. ${res.acks[i].isOk ? "✓" : "✗(${res.acks[i].code})"} ${describeDslAction(batch.actions[i])}'
      ];
      Map<String, dynamic>? shot;
      for (final a in res.acks.reversed) {
        final p = a.detail['shot'];
        if (p is String && p.isNotEmpty) {
          shot = Map<String, dynamic>.from(a.detail);
          break;
        }
      }
      if (skillId != null) store.recordSkillRun(skillId, ok: ok);
      if (!mounted) return;
      setState(() {
        _running = false;
        _lastOk = ok;
        _lastSummary = ok
            ? '完成：${batch.actions.length}/${batch.actions.length} 步全部成功，耗时 ${sw.elapsedMilliseconds}ms（0 次模型调用）'
            : '未完整跑完：${res.acks.where((a) => a.isOk).length}/${batch.actions.length} 步成功，耗时 ${sw.elapsedMilliseconds}ms（${_cancelRun ? "手动停止" : "步骤被拒或执行失败"}）';
        _lastSteps = steps;
        _lastShot = shot;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _running = false;
        _lastOk = false;
        _lastSummary = '回放执行异常：$e';
        _lastSteps = const [];
        _lastShot = null;
      });
    }
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _deleteSkill(SkillItem sk) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除技能'),
        content: Text('确定删除「${sk.title}」（${sk.name}）吗？删除后模型将无法再调用此技能。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok == true) store.removeSkill(sk.id);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: store,
      builder: (context, _) {
        return Scaffold(
          appBar: AppBar(title: Text('技能宏（${store.skills.length}）')),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 88),
            children: [
              _buildIntroCard(context),
              if (_lastSummary.isNotEmpty) _buildLastRunCard(context),
              const SizedBox(height: 8),
              for (final sk in store.skills) _buildSkillCard(context, sk),
            ],
          ),
        );
      },
    );
  }

  Widget _buildIntroCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.bolt_rounded, color: scheme.primary, size: 20),
                const SizedBox(width: 6),
                const Expanded(
                  child: Text('技能宏 · 本地连续回放（省模型轮次）',
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '把固定流程沉淀成技能后：\n'
              '• 模型发一条 skill "技能名|参数=值" 或 skill_run 工具，本机一口气跑完整段 DSL，不再步步往返模型、省 token、操作更连贯；\n'
              '• 你也可以点下面「运行」带参数手动回放；步骤同样受 L1–L4 安全闸保护（可随时点「停止回放」中断）。\n'
              '• DSL 模板支持 {{参数}} 占位，最多 10 步，禁止嵌套调用 skill。',
              style: TextStyle(
                  fontSize: 12, height: 1.55, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                FilledButton.tonalIcon(
                  onPressed: _running ? null : _selfTest,
                  icon: const Icon(Icons.play_circle_outline_rounded, size: 17),
                  label: Text(_running ? '正在回放…' : '一键本地自检'),
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: _running ? null : () => _showEditor(null),
                  icon: const Icon(Icons.add_rounded, size: 17),
                  label: const Text('新建技能'),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  ),
                ),
                if (_running)
                  OutlinedButton.icon(
                    onPressed: () => setState(() => _cancelRun = true),
                    icon: const Icon(Icons.stop_rounded, size: 17, color: Colors.redAccent),
                    label: const Text('停止回放', style: TextStyle(color: Colors.redAccent)),
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLastRunCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = _running
        ? scheme.primary
        : (_lastOk == true ? const Color(0xFF1D9A5B) : const Color(0xFFD64545));
    final shotPath = _lastShot?['shot']?.toString();
    return Card(
      color: scheme.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (_running)
                  const SizedBox(
                      width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                else
                  Icon(_lastOk == true ? Icons.check_circle_rounded : Icons.info_outline_rounded,
                      size: 17, color: color),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(_lastLabel ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(_lastSummary, style: TextStyle(fontSize: 12, color: color, fontWeight: FontWeight.w600)),
            if (_lastSteps.isNotEmpty) ...[
              const SizedBox(height: 6),
              for (final s in _lastSteps)
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Text(s, style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant)),
                ),
            ],
            if (shotPath != null) ...[
              const SizedBox(height: 8),
              Text('最后一步截图回执（${_lastShot?['w']}×${_lastShot?['h']}）',
                  style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 240),
                  child: Image.file(File(shotPath),
                      fit: BoxFit.contain,
                      errorBuilder: (_, __, ___) =>
                          const Text('截图文件已被清理', style: TextStyle(fontSize: 11))),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildSkillCard(BuildContext context, SkillItem sk) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 8, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(sk.title,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700)),
                          ),
                          const SizedBox(width: 6),
                          if (sk.builtin)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                              decoration: BoxDecoration(
                                color: scheme.primary.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Text('内置',
                                  style: TextStyle(fontSize: 9.5, color: scheme.primary)),
                            ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text('${sk.name} · 运行 ${sk.useCount} 次（成功 ${sk.okCount}）',
                          style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
                    ],
                  ),
                ),
                Switch(
                  value: sk.enabled,
                  onChanged: (v) => store.setSkillEnabled(sk.id, v),
                ),
              ],
            ),
            if (sk.desc.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2, bottom: 6),
                child: Text(sk.desc, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
              ),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(9),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(sk.dsl,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5, height: 1.4)),
            ),
            if (sk.params.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Wrap(
                  spacing: 6,
                  children: [
                    for (final e in sk.params.entries)
                      Chip(
                        visualDensity: VisualDensity.compact,
                        label: Text('${e.key}=${e.value}',
                            style: const TextStyle(fontSize: 10.5)),
                      ),
                  ],
                ),
              ),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton.icon(
                  onPressed: () => _showEditor(sk),
                  icon: const Icon(Icons.edit_outlined, size: 16),
                  label: const Text('编辑'),
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                ),
                TextButton.icon(
                  onPressed: () => _deleteSkill(sk),
                  icon: const Icon(Icons.delete_outline_rounded, size: 16, color: Colors.redAccent),
                  label: const Text('删除', style: TextStyle(color: Colors.redAccent)),
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                ),
                const SizedBox(width: 4),
                FilledButton.tonalIcon(
                  onPressed: (_running || !sk.enabled) ? null : () => _runSkill(sk),
                  icon: const Icon(Icons.play_arrow_rounded, size: 17),
                  label: const Text('运行'),
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showEditor(SkillItem? old) async {
    final nameC = TextEditingController(text: old?.name ?? '');
    final titleC = TextEditingController(text: old?.title ?? '');
    final descC = TextEditingController(text: old?.desc ?? '');
    final paramsC = TextEditingController(
        text: (old?.params.entries.map((e) => '${e.key}=${e.value}').toList() ?? const ['app=com.android.settings']).join(', '));
    final dslC = TextEditingController(
        text: old?.dsl ?? 'open {{app}} ttl=8000 ; wait 500 ; shot ttl=4000');

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(old == null ? '新建技能宏' : '编辑技能宏'),
        content: SizedBox(
          width: 400,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: nameC,
                  enabled: old == null || !old.builtin,
                  decoration: const InputDecoration(
                    labelText: '英文标识 name（模型调用名）',
                    hintText: '例如 open-settings-shot',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: titleC,
                  decoration: const InputDecoration(
                    labelText: '显示名 title',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: descC,
                  decoration: const InputDecoration(
                    labelText: '适用场景说明 desc（模型据此决定何时调用）',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: paramsC,
                  decoration: const InputDecoration(
                    labelText: '默认参数（逗号分隔：app=com.xxx, key=v2）',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: dslC,
                  minLines: 3,
                  maxLines: 8,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5),
                  decoration: const InputDecoration(
                    labelText: 'DSL 模板（最多 10 步；{{key}} 参数占位）',
                    alignLabelWithHint: true,
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  '提示：直接用 {{参数名}} 占位即可，保存和运行时会自动处理引号与转义（注意不要给 wait 加 ttl 等不支持修饰符）。',
                  style: TextStyle(fontSize: 11, color: Colors.grey),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消')),
          FilledButton(
            onPressed: () async {
              final params = <String, String>{};
              for (final seg in paramsC.text.split(RegExp(r'[,，\s]+'))) {
                final s = seg.trim();
                if (s.isEmpty || !s.contains('=')) continue;
                final idx = s.indexOf('=');
                final k = s.substring(0, idx).trim();
                final v = s.substring(idx + 1).trim();
                if (k.isNotEmpty) params[k] = v;
              }
              final dslNorm = normalizeQuotedPlaceholders(dslC.text.trim());
              final r = store.saveSkill(
                name: nameC.text,
                dsl: dslNorm,
                title: titleC.text,
                desc: descC.text,
                params: params,
              );
              if (!r.ok) {
                ScaffoldMessenger.of(ctx).showSnackBar(
                    SnackBar(content: Text('保存失败：${r.error}')));
                return;
              }
              Navigator.of(ctx).pop(true);
            },
            child: const Text('保存'),
          ),
        ],
      ),
    );
    nameC.dispose();
    titleC.dispose();
    descC.dispose();
    paramsC.dispose();
    dslC.dispose();
    if (saved == true) _snack('技能已保存并立即生效');
  }

  /// 把模板里手写的 "{{key}}" 规范成占位写法，避免渲染时多套一层双引号。
  String normalizeQuotedPlaceholders(String dsl) {
    return dsl.replaceAll(
        RegExp(r'"\{\{\s*([A-Za-z_][A-Za-z0-9_]*)\s*\}\}"'), r'{{$1}}');
  }
}
