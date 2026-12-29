import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models.dart';
import '../model_comparison.dart';
import '../model_nexus.dart';
import '../p2_capabilities.dart';

class ComparisonPage extends StatefulWidget {
  final List<ModelChannel> channels;
  final String? initialQuestion;
  final String? arenaCaseId;
  const ComparisonPage({
    super.key,
    required this.channels,
    this.initialQuestion,
    this.arenaCaseId,
  });
  @override
  State<ComparisonPage> createState() => _ComparisonPageState();
}

class _ComparisonPageState extends State<ComparisonPage> {
  final input = TextEditingController();
  late final choices = widget.channels.where(comparisonEligible).toList();
  final selected = <String>{};
  final results = <Proposal>[];
  final grades = <String, int>{};
  ComparisonRound? round;
  Proposal? summary;
  bool running = false;
  bool cancelled = false;
  String? reviewer;
  String? arenaRoundId;
  int get successes => results.where((r) => r.ok).length;

  @override
  void initState() {
    super.initState();
    input.text = widget.initialQuestion ?? '';
  }

  @override
  void dispose() {
    round?.stop();
    input.dispose();
    super.dispose();
  }

  void reset() {
    round?.stop();
    setState(() {
      round = null;
      running = false;
      cancelled = false;
      results.clear();
      grades.clear();
      summary = null;
      reviewer = null;
      arenaRoundId = null;
    });
  }

  Future<void> start() async {
    final active = ComparisonRound(
        input.text, choices.where((c) => selected.contains(c.id)));
    setState(() {
      round = active;
      running = true;
    });
    await active.compare((r) {
      if (mounted && active == round) setState(() => results.add(r));
    });
    if (mounted && active == round) {
      setState(() => running = false);
      if (!cancelled && widget.arenaCaseId != null) {
        arenaRoundId = 'arena_${DateTime.now().microsecondsSinceEpoch}';
        try {
          await _persistArenaResults();
        } catch (_) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('竞技场评分板无法写入，回答仍只保留在本页。')),
            );
          }
        }
      }
    }
  }

  Future<void> _persistArenaResults() async {
    final active = round;
    final id = arenaRoundId;
    final caseId = widget.arenaCaseId;
    if (active == null || id == null || caseId == null) return;
    final prefs = await SharedPreferences.getInstance();
    final board = P2ArenaBoard(prefs);
    await board.load();
    for (final channel in active.channels) {
      final result =
          results.where((e) => e.channel.id == channel.id).firstOrNull;
      await board.record(P2ArenaScore(
        roundId: id,
        caseId: caseId,
        channelId: channel.id,
        channelName: channel.name,
        model: channel.model,
        elapsedMs: result?.elapsedMs ?? 0,
        costTier: modelCostLabel(channel.costTier),
        succeeded: result?.ok == true,
        quality: grades[channel.id],
        createdAt: DateTime.now().millisecondsSinceEpoch,
      ));
    }
  }

  Future<void> _setGrade(String channelId, int? value) async {
    setState(() {
      if (value == null) {
        grades.remove(channelId);
      } else {
        grades[channelId] = value;
      }
    });
    if (widget.arenaCaseId != null && arenaRoundId != null) {
      try {
        await _persistArenaResults();
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('评分板无法写入。')),
          );
        }
      }
    }
  }

  Future<void> merge() async {
    final active = round!;
    final id = reviewer!;
    final c = active.channels.firstWhere((e) => e.id == id);
    final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
                title: const Text('确认发送候选回答'),
                content: Text(
                    '将原问题和 $successes 份完整回答发送给 ${c.name}（${c.model}）进行比较和汇总。会额外请求一次，可能产生费用。'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('取消')),
                  FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('确认汇总'))
                ]));
    if (ok != true || !mounted || active != round) return;
    setState(() {
      running = true;
      summary = null;
    });
    final r = await active.negotiate(id);
    if (mounted && active == round && !cancelled)
      setState(() {
        summary = r;
        running = false;
      });
  }

  Widget card(Proposal r, {bool merged = false}) {
    final c = r.channel;
    return Card(
        child: Padding(
            padding: const EdgeInsets.all(14),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${merged ? '协商结果 · ' : ''}${c.name} · ${c.model}',
                  style: Theme.of(context).textTheme.titleMedium),
              Text('${r.elapsedMs} ms · 预估成本${modelCostLabel(c.costTier)}'),
              const Divider(),
              SelectableText(r.error ?? r.answer),
              if (r.ok && !merged) ...[
                const SizedBox(height: 10),
                const Text('回答质量评分（1–5）'),
                Wrap(spacing: 5, children: [
                  for (int v = 1; v <= 5; v++)
                    ChoiceChip(
                        showCheckmark: false,
                        label: Text('$v'),
                        selected: grades[c.id] == v,
                        onSelected: (on) => _setGrade(c.id, on ? v : null))
                ])
              ]
            ])));
  }

  @override
  Widget build(BuildContext context) {
    final active = round;
    final failures = results.length - successes;
    return Scaffold(
        appBar: AppBar(title: const Text('多模型比较与协商')),
        body: SafeArea(
            child: ListView(padding: const EdgeInsets.all(16), children: [
          if (active == null) ...[
            TextField(
                controller: input,
                minLines: 3,
                maxLines: 7,
                maxLength: 4000,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                    labelText: '要比较的问题', border: OutlineInputBorder())),
            Text('选择 2–3 个渠道', style: Theme.of(context).textTheme.titleMedium),
            const Text('只发送本页问题。每个渠道请求一次，可能产生费用。成本和隐私按渠道设置显示。'),
            if (choices.length < 2)
              const Padding(
                  padding: EdgeInsets.symmetric(vertical: 14),
                  child: Text('请在设置中配置至少两个 API 渠道，填写模型与密钥。支持 HTTPS 或本机回环地址。')),
            for (final c in choices)
              CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: selected.contains(c.id),
                  title: Text('${c.name} · ${c.model}'),
                  subtitle: Text(
                      '${Uri.parse(c.baseUrl.trim()).host} · ${modelPrivacyLabel(c.privacyTier)} · 预估成本${modelCostLabel(c.costTier)}'),
                  onChanged: selected.length >= 3 && !selected.contains(c.id)
                      ? null
                      : (v) => setState(() {
                            if (v == true) {
                              selected.add(c.id);
                            } else {
                              selected.remove(c.id);
                            }
                          })),
            FilledButton(
                onPressed: selected.length >= 2 &&
                        input.text.trim().isNotEmpty &&
                        input.text.length <= 4000
                    ? start
                    : null,
                child: Text('并行比较（${selected.length}）'))
          ] else ...[
            SelectableText(active.question,
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            if (running) const LinearProgressIndicator(),
            Text(
                '${cancelled ? "已停止 · " : ""}已返回 ${results.length}/${active.channels.length} · 成功 $successes · 失败 $failures${results.length == active.channels.length ? " · 失败率 ${(100 * failures / results.length).toStringAsFixed(0)}%" : ""}'),
            if (running)
              OutlinedButton(
                  onPressed: () {
                    active.stop();
                    setState(() {
                      running = false;
                      cancelled = true;
                    });
                  },
                  child: const Text('停止请求')),
            if (!running)
              OutlinedButton(onPressed: reset, child: const Text('重新选择渠道')),
            if (summary != null) card(summary!, merged: true),
            if (!cancelled && successes >= 2 && !running) ...[
              const Text('指定一个渠道评审各方案，梳理分歧并给出建议。'),
              Wrap(spacing: 8, children: [
                for (final c in active.channels)
                  ChoiceChip(
                      label: Text('${c.name} · ${c.model}'),
                      selected: reviewer == c.id,
                      onSelected: (on) =>
                          setState(() => reviewer = on ? c.id : null))
              ]),
              FilledButton.tonal(
                  onPressed: reviewer == null ? null : merge,
                  child: const Text('协商汇总'))
            ],
            for (final r in results) card(r),
            const Text('评分和回答仅在本页保留。')
          ]
        ])));
  }
}
