import 'dart:async';
import 'package:material_ui/material_ui.dart';
import '../dream.dart';
import '../models.dart';
import '../store.dart';

class DreamPage extends StatefulWidget {
  final AppStore store;
  final ChatSession session;
  final bool Function() busy;
  final DreamRequest Function(ModelChannel, List<DreamCandidate>)
      requestFactory;
  const DreamPage(
      {super.key,
      required this.store,
      required this.session,
      this.requestFactory = DreamRequest.new,
      required this.busy});
  @override
  State<DreamPage> createState() => _DreamPageState();
}

class _DreamPageState extends State<DreamPage> with WidgetsBindingObserver {
  AppStore get store => widget.store;
  DreamJournal get journal => store.dreamJournal;
  Timer? timer;
  bool idle = false, prepared = false, viewingReport = false;
  int limit = 3;
  List<DreamCandidate> pending = [];
  final chosen = <int>{};
  DreamRequest? running;
  DreamReport? report;
  final suggestions = <DreamCandidate, String>{};
  String note = '';
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    timer?.cancel();
    running?.stop();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    timer?.cancel();
    if (state == AppLifecycleState.resumed) arm();
  }

  void arm() {
    timer?.cancel();
    if (!idle || running != null || prepared || viewingReport) return;
    timer = Timer(const Duration(seconds: 15), () {
      if (!mounted ||
          ModalRoute.of(context)?.isCurrent != true ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed)
        return;
      if (widget.busy()) {
        arm();
        return;
      }
      prepare();
    });
  }

  void prepare() {
    timer?.cancel();
    setState(() {
      idle = false;
      prepared = true;
      pending = journal.prepare(store.taskPlans, widget.session.id, limit);
      chosen.clear();
      note = pending.isEmpty ? '暂无可整理的计划。可在长期计划中创建目标。' : '';
    });
  }

  void reset() {
    setState(() {
      prepared = false;
      pending = [];
      chosen.clear();
      note = '';
      report = null;
      suggestions.clear();
    });
  }

  void finish(String outcome, int count, int ms, int total) {
    final r = DreamReport(
        DateTime.now().millisecondsSinceEpoch, count, ms, total, outcome);
    journal.record(r);
    unawaited(store.save());
    if (mounted)
      setState(() {
        running = null;
        report = r;
        note = outcome == '成功'
            ? '收到 $total 条建议，逐条审核后才会修改计划。'
            : '本轮$outcome，未修改计划。';
      });
  }

  Future<void> send() async {
    final c = store.currentChannel?.copy();
    if (c == null || !dreamEligible(c) || running != null || chosen.isEmpty)
      return;
    final selection = [
      for (int i = 0; i < pending.length; i++)
        if (chosen.contains(i)) pending[i]
    ];
    final approved = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
                title: const Text('确认发送给当前模型'),
                content: SingleChildScrollView(
                    child: Text([
                  '${c.name} · ${c.model}\n${Uri.parse(c.baseUrl.trim()).host}',
                  '只发送以下计划的标题、状态和下一步。请求 1 次，可能产生费用。',
                  for (final p in selection)
                    '${p.title}\n${p.status == 'active' ? '进行中' : '计划中'} · ${p.step.isEmpty ? '未设置下一步' : p.step}'
                ].join('\n\n'))),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('取消')),
                  FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('确认生成'))
                ]));
    if (!mounted || approved != true) return;
    final current = store.currentChannel;
    if (widget.busy() ||
        current == null ||
        current.id != c.id ||
        current.model != c.model ||
        current.apiKey != c.apiKey ||
        current.baseUrl != c.baseUrl ||
        !dreamEligible(current) ||
        selection.any((p) => !p.matches(store.taskPlanById(p.id)))) {
      setState(() => note = '任务运行中，或模型、计划已变化。请重新准备。');
      return;
    }
    final request = widget.requestFactory(c, selection);
    final watch = Stopwatch()..start();
    setState(() {
      running = request;
      note = '等待 ${c.model} 返回建议…';
    });
    String outcome = '失败';
    try {
      final result = await request.run();
      if (mounted && !request.stopped) {
        for (final e in result.entries) {
          suggestions[selection[e.key - 1]] = e.value;
        }
        outcome = '成功';
      }
    } on TimeoutException {
      outcome = '超时';
    } catch (_) {
      outcome = '失败';
    }
    finish(request.stopped ? '停止' : outcome, selection.length,
        watch.elapsedMilliseconds, suggestions.length);
  }

  void decide(DreamCandidate p, bool yes) {
    final proposal = suggestions[p];
    if (proposal == null || report == null) return;
    if (!p.matches(store.taskPlanById(p.id))) {
      setState(() {
        suggestions.remove(p);
        note = '原计划已变更，建议已失效。';
      });
      return;
    }
    if (yes) {
      if (store.policyFor(widget.session).isReadOnly) {
        setState(() => note = '当前会话仅可查看，未修改计划。');
        return;
      }
      if (!store.updateTaskPlanNextStep(p.id, proposal)) return;
    }
    journal.vote(p, report!, yes);
    unawaited(store.save());
    setState(() {
      suggestions.remove(p);
      note = yes ? '已更新下一步，可在长期计划中查看。' : '已记录反馈，原计划未变。';
    });
  }

  Widget review(DreamCandidate p) => Card(
      child: Padding(
          padding: const EdgeInsets.all(14),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(p.title, style: Theme.of(context).textTheme.titleMedium),
            Text('原下一步 · ${p.step.isEmpty ? '未设置' : p.step}'),
            const Divider(),
            SelectableText(suggestions[p]!),
            Wrap(spacing: 8, children: [
              TextButton(
                  onPressed: () => decide(p, false), child: const Text('不采纳')),
              FilledButton(
                  onPressed: () => decide(p, true),
                  child: const Text('采纳并更新下一步'))
            ])
          ])));
  Widget organize() {
    final c = store.currentChannel;
    return Listener(
        onPointerDown: (_) => arm(),
        onPointerMove: (_) => arm(),
        child: ListView(padding: const EdgeInsets.all(16), children: [
          Text(c == null ? '尚未选择模型' : '${c.name} · ${c.model}',
              style: Theme.of(context).textTheme.titleMedium),
          if (!dreamEligible(c))
            const Text('请在聊天页选择带密钥的 API 渠道，支持 HTTPS 或本机回环地址。'),
          const Text(
              '整理当前会话关联及手动创建的未完成计划，跳过已暂停项。每轮最多请求一次，输出上限 1,024 tokens，75 秒超时。'),
          if (!prepared) ...[
            const SizedBox(height: 16),
            const Text('每轮计划上限'),
            Wrap(spacing: 10, children: [
              for (final n in [1, 3, 5])
                ChoiceChip(
                    label: Text('$n 项'),
                    selected: n == limit,
                    onSelected: (_) => setState(() => limit = n))
            ]),
            SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('本页空闲时准备一次'),
                subtitle: const Text('前台静置 15 秒后在本机筛选。勾选并确认后才会发送。'),
                value: idle,
                onChanged: (v) {
                  setState(() => idle = v);
                  arm();
                }),
            FilledButton(onPressed: prepare, child: const Text('立即准备'))
          ],
          if (note.isNotEmpty)
            Padding(
                padding: const EdgeInsets.symmetric(vertical: 14),
                child: Text(note)),
          if (running != null) ...[
            const LinearProgressIndicator(),
            TextButton(
                onPressed: () => running?.stop(), child: const Text('停止请求'))
          ] else if (prepared) ...[
            if (report == null && pending.isNotEmpty) ...[
              for (int i = 0; i < pending.length; i++)
                CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: chosen.contains(i),
                    title: Text(pending[i].title),
                    subtitle:
                        Text(pending[i].missing ? '未设置下一步' : pending[i].step),
                    onChanged: (yes) => setState(() {
                          if (yes == true) {
                            chosen.add(i);
                          } else {
                            chosen.remove(i);
                          }
                        })),
              FilledButton(
                  onPressed:
                      chosen.isNotEmpty && dreamEligible(c) ? send : null,
                  child: Text('预览发送内容（${chosen.length}）'))
            ],
            for (final p in suggestions.keys) review(p),
            TextButton(
                onPressed: reset,
                child: Text(suggestions.isEmpty ? '重新准备' : '放弃剩余建议并返回'))
          ]
        ]));
  }

  Widget reports() => ListView(padding: const EdgeInsets.all(16), children: [
        Text('最近 20 轮 · 本机统计', style: Theme.of(context).textTheme.titleMedium),
        const Text('采纳加 1，不采纳减 1。分数较高的类型优先入选，同分时优先最近更新。只改变本机排序。'),
        Text(
            '补充下一步 ${journal.emptyScore} 分 · 优化已有步骤 ${journal.existingScore} 分'),
        if (journal.reports.isEmpty)
          const Padding(
              padding: EdgeInsets.only(top: 24),
              child: Text('还没有实验报告。确认模型请求后会记录结果。')),
        for (final r in journal.reports)
          Card(
              child: ListTile(
                  title: Text('${r.outcome} · ${r.count} 项计划 · ${r.ms} ms'),
                  subtitle: Text(
                      '${DateTime.fromMillisecondsSinceEpoch(r.date).toString().split(".").first}\n建议 ${r.proposed} · 采纳 ${r.accepted} · 不采纳 ${r.rejected}')))
      ]);
  @override
  Widget build(BuildContext context) => DefaultTabController(
      length: 2,
      child: Scaffold(
          appBar: AppBar(
              title: const Text('空闲整理与实验报告'),
              bottom: TabBar(
                  onTap: (i) {
                    viewingReport = i == 1;
                    if (i == 1) {
                      timer?.cancel();
                    } else {
                      arm();
                    }
                  },
                  tabs: const [Tab(text: '整理计划'), Tab(text: '实验报告')])),
          body: SafeArea(
              child: TabBarView(
                  physics: const NeverScrollableScrollPhysics(),
                  children: [organize(), reports()]))));
}
