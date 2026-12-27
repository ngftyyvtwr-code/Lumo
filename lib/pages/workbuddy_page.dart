import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import '../models.dart';
import '../phone_control.dart';
import '../store.dart';
import '../workbuddy_config.dart';
import '../workbuddy_ui.dart';

/// WorkBuddy 外脑（界面驱动）设置与一键真机 POC 测试页。
/// 说明：UI 驱动通道没有 function calling、没有流式，不替代带工具的主循环与斗地主实时决策，
/// 而是提供「ask_workbuddy 慢思考工具」与「WorkBuddy UI 模型渠道」两种用法。
class WorkBuddyPage extends StatefulWidget {
  final AppStore store;
  const WorkBuddyPage({super.key, required this.store});

  @override
  State<WorkBuddyPage> createState() => _WorkBuddyPageState();
}

class _WorkBuddyPageState extends State<WorkBuddyPage> {
  bool _loading = true;
  bool _toolEnabled = true;
  bool _fallbackDeepSeek = true;
  bool _preferCopy = true;
  int _timeoutSec = 120;

  final _promptCtl = TextEditingController(text: 'Reply with exactly OK');
  bool _testing = false;
  final List<String> _logs = <String>[];
  String _lastResult = '';
  bool _a11yReady = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final values = await Future.wait<dynamic>([
      WbConfig.toolEnabled(),
      WbConfig.fallbackDeepSeek(),
      WbConfig.preferCopy(),
      WbConfig.timeoutSec(),
      WbConfig.lastPocResult(),
      PhoneControl.status(),
    ]);
    if (!mounted) return;
    final st = values[5] as PhoneControlStatus;
    setState(() {
      _toolEnabled = values[0] as bool;
      _fallbackDeepSeek = values[1] as bool;
      _preferCopy = values[2] as bool;
      _timeoutSec = values[3] as int;
      _lastResult = values[4] as String;
      _a11yReady = st.ready;
      _loading = false;
    });
  }

  @override
  void dispose() {
    _promptCtl.dispose();
    super.dispose();
  }

  Future<void> _runPoc() async {
    final prompt = _promptCtl.text.trim();
    if (prompt.isEmpty || _testing) return;

    setState(() {
      _testing = true;
      _logs.clear();
      _lastResult = '';
    });
    _addLog('开始 POC：${prompt.length} 字，超时上限 ${_timeoutSec}s');

    final client = WorkBuddyUiClient(onLog: _addLog);
    final res = await client.ask(
      prompt,
      timeout: Duration(seconds: _timeoutSec),
      preferCopyFullText: _preferCopy,
      returnToCaller: true,
      isCancelled: () => !_testing,
    );
    if (!mounted) return;
    final summary = StringBuffer()
      ..writeln(res.ok ? '✅ 测试成功' : '❌ 测试失败：${res.error}')
      ..writeln('耗时：${(res.elapsedMs / 1000).toStringAsFixed(1)}s · 剪贴板全文：${res.viaCopy ? "是" : "否"}');
    if (res.reply.isNotEmpty) {
      summary.writeln('\n回复内容：\n${res.reply}');
    }
    await WbConfig.setLastPocResult(summary.toString());
    // 通过原生 getExternalFilesDir 写文件（100% 绕过作用域存储路径限制，adb 可直接 cat）
    final jsonPayload = jsonEncode({
      ...res.toJson(),
      'logs': res.logs,
      'prompt': prompt,
      'summary': summary.toString(),
      'ts': DateTime.now().toIso8601String(),
    });
    try {
      final wr = await PhoneControl.call('writeAppFile', {
        'name': 'wb_poc_result.json',
        'content': jsonPayload,
      });
      debugPrint('WB writeAppFile: $wr');
    } catch (_) {}
    try {
      final dir = Directory('/storage/emulated/0/Android/data/com.pocketagent.pocket_agent/files');
      if (!dir.existsSync()) dir.createSync(recursive: true);
      await File('${dir.path}/wb_poc_result_fallback.json').writeAsString(jsonPayload);
    } catch (_) {}
    setState(() {
      _testing = false;
      _lastResult = summary.toString();
    });
  }

  void _addLog(String m) {
    if (!mounted) return;
    setState(() {
      _logs.add('${DateTime.now().hour.toString().padLeft(2, '0')}:${DateTime.now().minute.toString().padLeft(2, '0')}:${DateTime.now().second.toString().padLeft(2, '0')}  $m');
    });
  }

  Future<void> _addOrUseWbChannel() async {
    ModelChannel? existing;
    for (final c in widget.store.channels) {
      if (c.kind == 'workbuddy_ui') {
        existing = c;
        break;
      }
    }
    if (existing == null) {
      existing = ModelChannel(
        id: DateTime.now().microsecondsSinceEpoch.toString(),
        name: 'WorkBuddy App（界面驱动）',
        baseUrl: '',
        apiKey: 'workbuddy_ui',
        model: 'workbuddy-ui',
        kind: 'workbuddy_ui',
      );
      widget.store.upsertChannel(existing);
    }
    widget.store.selectChannel(existing.id);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text('已添加并切换到「WorkBuddy App（界面驱动）」渠道，返回聊天即可直接向 WorkBuddy 提问'),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('WorkBuddy 外脑（界面驱动）')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(12),
              children: [
                Card(
                  color: _a11yReady
                      ? scheme.primaryContainer.withOpacity(0.35)
                      : scheme.errorContainer.withOpacity(0.45),
                  child: ListTile(
                    leading: Icon(
                      _a11yReady ? Icons.check_circle_outline : Icons.warning_amber_rounded,
                      color: _a11yReady ? scheme.primary : scheme.error,
                    ),
                    title: Text(_a11yReady ? '无障碍服务已就绪' : '无障碍服务未连接'),
                    subtitle: Text(_a11yReady
                        ? 'WorkBuddy 通道通过无障碍读取按钮与输入框，不需要 API Key'
                        : '需要先在系统设置开启「Lumo」无障碍服务才能驱动 WorkBuddy'),
                    trailing: _a11yReady
                        ? null
                        : TextButton(
                            onPressed: () => PhoneControl.openSettings(),
                            child: const Text('去开启'),
                          ),
                  ),
                ),
                const SizedBox(height: 8),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('两种使用方式', style: Theme.of(context).textTheme.titleSmall),
                        const SizedBox(height: 6),
                        const Text(
                          '1. ask_workbuddy 慢思考工具：保持 DeepSeek 主渠道不变，主模型需要深度思考、写长文或分析时会主动调用 WorkBuddy 作为外脑，拿到结果后继续完成你的任务（带工具操作与斗地主仍然走 DeepSeek）。\n\n'
                          '2. WorkBuddy UI 模型渠道：单独建一个「WorkBuddy App」渠道并设为当前，你在聊天框发的每一句话都直接交给 WorkBuddy 界面回答（不支持工具调用，失败自动回退 DeepSeek 渠道）。',
                          style: TextStyle(fontSize: 13, height: 1.5),
                        ),
                        const SizedBox(height: 10),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton.tonalIcon(
                            onPressed: _addOrUseWbChannel,
                            icon: const Icon(Icons.hub_outlined, size: 18),
                            label: const Text('添加并切换到 WorkBuddy UI 渠道'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Card(
                  child: Column(
                    children: [
                      SwitchListTile(
                        title: const Text('启用 ask_workbuddy 外脑工具'),
                        subtitle: const Text('允许主模型在思考时调用 WorkBuddy（会消耗 WorkBuddy 积分）'),
                        value: _toolEnabled,
                        onChanged: (v) async {
                          await WbConfig.setToolEnabled(v);
                          setState(() => _toolEnabled = v);
                        },
                      ),
                      SwitchListTile(
                        title: const Text('失败后自动回退 DeepSeek'),
                        subtitle: const Text('WorkBuddy 超时/失败时，自动切回 API 渠道继续完成'),
                        value: _fallbackDeepSeek,
                        onChanged: (v) async {
                          await WbConfig.setFallbackDeepSeek(v);
                          setState(() => _fallbackDeepSeek = v);
                        },
                      ),
                      SwitchListTile(
                        title: const Text('优先点「复制」读取完整回复'),
                        subtitle: const Text('避免长回复截断；读取后会自动还原你原来的剪贴板内容'),
                        value: _preferCopy,
                        onChanged: (v) async {
                          await WbConfig.setPreferCopy(v);
                          setState(() => _preferCopy = v);
                        },
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                        child: Row(
                          children: [
                            const Text('等待超时：', style: TextStyle(fontSize: 13)),
                            const SizedBox(width: 8),
                            Wrap(
                              spacing: 6,
                              children: [60, 120, 180, 240].map((s) {
                                return ChoiceChip(
                                  label: Text('${s}s'),
                                  selected: _timeoutSec == s,
                                  onSelected: (_) async {
                                    await WbConfig.setTimeoutSec(s);
                                    setState(() => _timeoutSec = s);
                                  },
                                );
                              }).toList(),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('一键真机 POC 测试', style: Theme.of(context).textTheme.titleSmall),
                        const SizedBox(height: 4),
                        Text(
                          '点击后 PocketAgent 会自动切到 WorkBuddy 发一条测试消息、等待回复并读回全文，最后自动切回本页。',
                          style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          children: [
                            ActionChip(
                              label: const Text('预设1：回复 OK（最快）', style: TextStyle(fontSize: 12)),
                              onPressed: _testing
                                  ? null
                                  : () => setState(() =>
                                      _promptCtl.text = 'Reply with exactly OK'),
                            ),
                            ActionChip(
                              label: const Text('预设2：中文短问答', style: TextStyle(fontSize: 12)),
                              onPressed: _testing
                                  ? null
                                  : () => setState(() => _promptCtl.text =
                                      '请用三点简要说明远程办公的优缺点，总共不超过80字。'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: _promptCtl,
                          enabled: !_testing,
                          maxLines: 2,
                          decoration: const InputDecoration(
                            labelText: '测试问题',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: FilledButton.icon(
                                onPressed: _testing ? null : _runPoc,
                                icon: _testing
                                    ? const SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(strokeWidth: 2),
                                      )
                                    : const Icon(Icons.play_arrow_rounded, size: 20),
                                label: Text(_testing ? '正在驱动 WorkBuddy…' : '开始测试（驱动 WorkBuddy）'),
                              ),
                            ),
                            if (_testing) ...[
                              const SizedBox(width: 8),
                              OutlinedButton(
                                onPressed: () => setState(() => _testing = false),
                                child: const Text('取消'),
                              ),
                            ],
                          ],
                        ),
                        if (_testing) ...[
                          const SizedBox(height: 10),
                          const LinearProgressIndicator(),
                        ],
                        if (_logs.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Container(
                            width: double.infinity,
                            constraints: const BoxConstraints(maxHeight: 160),
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: scheme.surfaceContainerHighest.withOpacity(0.5),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: SingleChildScrollView(
                              child: SelectableText(
                                _logs.join('\n'),
                                style: const TextStyle(fontSize: 11.5, height: 1.45),
                              ),
                            ),
                          ),
                        ],
                        if (_lastResult.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              border: Border.all(color: scheme.outlineVariant),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: SelectableText(_lastResult, style: const TextStyle(fontSize: 13, height: 1.45)),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}
