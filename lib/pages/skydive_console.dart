import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../skydive/dsl.dart';
import '../skydive/executor.dart';
import '../skydive/safety.dart';
import '../skydive/snapshot.dart';
import '../permission_policy.dart';
import '../store.dart';

/// Skydive DSL v2 控制台（规范阶段一验收要求的「本地测试入口」）：
/// 不经过模型，直接在这里看当前 UI 快照（@nX / seq / hash）、输入 DSL 批次、
/// 预解析（看 digest）或提交执行，并查看每条动作的回执（phase / result / code / ms）。
class SkydiveConsolePage extends StatefulWidget {
  final AppStore store;
  const SkydiveConsolePage({super.key, required this.store});

  @override
  State<SkydiveConsolePage> createState() => _SkydiveConsolePageState();
}

class _SkydiveConsolePageState extends State<SkydiveConsolePage> {
  final TextEditingController _input = TextEditingController();
  late final DslExecutor _exec;
  UiSnapshot? _snap;
  bool _busy = false;
  DslBatch? _preview;
  String? _previewError;
  String? _submitError;
  final List<DslBatchResult> _results = [];

  @override
  void initState() {
    super.initState();
    _exec = DslExecutor(
      autoApproveAll: widget.store.autoApproveAllTools,
      policyDecide: (verb, isPhone, readOnlyAction, level, safetyAllowed) {
        final session = widget.store.currentSession;
        final policy = session == null
            ? PermissionPolicy(
                mode: widget.store.permissionMode,
                phoneConfirm: widget.store.phoneConfirm)
            : widget.store.policyFor(session);
        return policy.decide(
          level: level,
          safetyAllowed: safetyAllowed,
          isPhone: isPhone,
          readOnlyAction: readOnlyAction,
        );
      },
      confirm: _confirm,
      ask: _ask,
    );
    _refresh();
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    final s = await _exec.refreshSnapshot();
    if (!mounted) return;
    setState(() => _snap = s);
  }

  Future<bool> _confirm(DslAction action, SafetyDecision safety) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('需要你确认（${safety.level}）'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('动作：${action.verb}'),
            const SizedBox(height: 6),
            Text('风险：${safety.reason}',
                style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Text('目标：${_snap?.pkg ?? ''}',
                style: const TextStyle(fontSize: 12)),
          ],
        ),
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

  Future<bool> _ask(String question, int ttlMs) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('助手提问（ask）'),
        content: Text(question),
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

  void _doPreview() {
    final text = _input.text;
    setState(() {
      _preview = null;
      _previewError = null;
      try {
        final b = DslParser.parse(text);
        _preview = b;
      } on DslError catch (e) {
        _previewError = e.toString();
      }
    });
  }

  Future<void> _doSubmit() async {
    if (_busy) return;
    final text = _input.text;
    DslBatch batch;
    try {
      batch = DslParser.parse(text);
    } on DslError catch (e) {
      setState(() {
        _submitError = e.toString();
        _preview = null;
      });
      return;
    }
    setState(() {
      _busy = true;
      _submitError = null;
    });
    _exec.autoApproveAll = widget.store.autoApproveAllTools;
    if (_snap == null) await _refresh();
    final res = await _exec.submit(batch);
    // 执行完页面多半已变化：重新抓快照（seq+1），旧 @节点引用作废
    final s = await _exec.refreshSnapshot();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _results.insert(0, res);
      _snap = s;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final snap = _snap;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Skydive DSL 控制台'),
        actions: [
          IconButton(
            tooltip: '重新抓取快照',
            onPressed: _busy ? null : _refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('当前 UI 快照',
                      style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 13.5,
                          color: scheme.primary)),
                  const SizedBox(height: 6),
                  if (snap == null)
                    const Text('还没有快照：请确认无障碍「屏幕操作」已开启，然后点右上角刷新',
                        style: TextStyle(fontSize: 12.5))
                  else ...[
                    Text(
                      'seq=${snap.seq}  hash="${snap.hash}"  pkg=${snap.pkg}\n'
                      '屏幕 ${snap.width}x${snap.height} · 节点 ${snap.nodes.length} 个'
                      '${snap.truncated ? '（已截断）' : ''}',
                      style: const TextStyle(
                          fontSize: 12.5, fontFamily: 'monospace', height: 1.5),
                    ),
                    const SizedBox(height: 4),
                    Theme(
                      data: Theme.of(context)
                          .copyWith(dividerColor: Colors.transparent),
                      child: ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        childrenPadding: EdgeInsets.zero,
                        title: const Text('展开节点列表（@nX 只对本快照有效）',
                            style: TextStyle(fontSize: 12)),
                        children: [
                          for (final n in snap.nodes)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 1),
                              child: SelectableText(
                                n.promptLine,
                                style: const TextStyle(
                                    fontSize: 11.5, fontFamily: 'monospace'),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('DSL v2 批次',
                      style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 13.5,
                          color: scheme.primary)),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _input,
                    minLines: 2,
                    maxLines: 6,
                    style: const TextStyle(
                        fontFamily: 'monospace', fontSize: 13, height: 1.4),
                    decoration: const InputDecoration(
                      isDense: true,
                      border: OutlineInputBorder(),
                      hintText:
                          'tap @n3 ttl=900 at=1 hash="8f3a1b2c"\nswipe (540,1600) -> (540,600) dur=260 ttl=900\nor: tap "设置"; type "你好" then=ENTER',
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      OutlinedButton(
                        onPressed: _busy ? null : _doPreview,
                        child: const Text('预解析'),
                      ),
                      FilledButton(
                        onPressed: _busy ? null : _doSubmit,
                        child: Text(_busy ? '执行中…' : '提交执行'),
                      ),
                      TextButton(
                        onPressed: () {
                          _input.text =
                              'swipe (540,1600) -> (540,600) dur=260 ttl=900';
                          _doPreview();
                        },
                        child: const Text('填入示例'),
                      ),
                      TextButton(
                        onPressed: () {
                          _input.text = 'shot';
                          _doPreview();
                        },
                        child: const Text('截图示例'),
                      ),
                      TextButton(
                        onPressed: () {
                          _input.text = 'shot rect=(100,300,980,1000)';
                          _doPreview();
                        },
                        child: const Text('区域截图示例'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  if (_previewError != null)
                    Text('预解析失败：$_previewError',
                        style: TextStyle(
                            fontSize: 12, color: scheme.error, height: 1.4)),
                  if (_submitError != null)
                    Text('解析失败，未执行：$_submitError',
                        style: TextStyle(
                            fontSize: 12, color: scheme.error, height: 1.4)),
                  if (_preview != null) ...[
                    Text(
                      '预解析通过：${_preview!.actions.length} 条动作 · digest=${_preview!.digest}',
                      style: TextStyle(fontSize: 12, color: scheme.primary),
                    ),
                    const SizedBox(height: 4),
                    SelectableText(
                      _preview!.actions
                          .map((a) => a.toJson().toString())
                          .join('\n'),
                      style: const TextStyle(
                          fontSize: 11, fontFamily: 'monospace', height: 1.4),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (_results.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text('执行回执（最新在前）',
                style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                    color: scheme.primary)),
            for (final r in _results) _resultCard(r, scheme),
          ],
        ],
      ),
    );
  }

  Widget _resultCard(DslBatchResult r, ColorScheme scheme) {
    final ok = r.allOk;
    return Card(
      margin: const EdgeInsets.only(top: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(ok ? Icons.check_circle : Icons.error_outline,
                    size: 18, color: ok ? Colors.green : scheme.error),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '批次 ${r.id}${r.finished ? ' · 已 done' : ''}',
                    style: const TextStyle(
                        fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            if (r.doneMessage != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('done：${r.doneMessage}',
                    style: const TextStyle(fontSize: 12.5)),
              ),
            const SizedBox(height: 4),
            for (final a in r.acks)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SelectableText(
                      '${a.id}  ${a.phase}  ${a.result}（${a.code}） ${a.ms}ms',
                      style: TextStyle(
                        fontSize: 12,
                        fontFamily: 'monospace',
                        color: a.isOk ? scheme.primary : scheme.error,
                      ),
                    ),
                    if (a.detail.isNotEmpty)
                      SelectableText(
                        a.detail.toString(),
                        style: const TextStyle(
                            fontSize: 11, fontFamily: 'monospace'),
                      ),
                    // shot 截图回传：直接把截到的画面显示在回执下面
                    if (a.detail['shot'] is String &&
                        (a.detail['shot'] as String).isNotEmpty &&
                        File(a.detail['shot'] as String).existsSync())
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: Image.file(
                            File(a.detail['shot'] as String),
                            height: 220,
                            fit: BoxFit.contain,
                            errorBuilder: (_, __, ___) =>
                                const Text('（截图预览加载失败）'),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
