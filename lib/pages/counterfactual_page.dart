import 'package:material_ui/material_ui.dart';
import '../counterfactual.dart';
import '../models.dart';
import '../store.dart';

class CounterfactualPage extends StatefulWidget {
  final AppStore store;
  final ChatSession session;
  final ValueChanged<String> onUseDraft;
  const CounterfactualPage(
      {super.key,
      required this.store,
      required this.session,
      required this.onUseDraft});
  @override
  State<CounterfactualPage> createState() => _CounterfactualPageState();
}

class _CounterfactualPageState extends State<CounterfactualPage> {
  final package = TextEditingController();
  final fields = [
    TextEditingController(text: 'shot'),
    TextEditingController(text: 'open "com.android.settings" ttl=8000 ; shot')
  ];
  final reports = <ForecastAlternative>[];
  bool ran = false;
  @override
  void dispose() {
    package.dispose();
    for (final c in fields) c.dispose();
    super.dispose();
  }

  void add() {
    if (fields.length >= 3) return;
    setState(() => fields.add(TextEditingController()));
  }

  void remove(int i) {
    if (fields.length <= 2) return;
    setState(() => fields.removeAt(i).dispose());
  }

  void simulate() {
    final pkg = package.text.trim().toLowerCase();
    final policy = widget.store.policyFor(widget.session);
    setState(() {
      reports
        ..clear()
        ..addAll(fields.map((c) => CounterfactualSimulator.evaluate(c.text,
            packageName: pkg, policy: policy)));
      ran = true;
    });
  }

  static String risk(ForecastStep s) => switch (s.kind) {
        ForecastKind.safe => '按当前规则放行',
        ForecastKind.review => '执行前需要审批',
        ForecastKind.deny => '当前权限或安全规则阻止',
        ForecastKind.unknown => '需要运行时检查'
      };
  Color color(BuildContext context, ForecastKind k) => switch (k) {
        ForecastKind.safe => Colors.green,
        ForecastKind.review => Colors.orange,
        ForecastKind.deny => Theme.of(context).colorScheme.error,
        ForecastKind.unknown => Colors.blueGrey
      };
  Widget alternative(int index, ForecastAlternative r) {
    if (!r.valid)
      return Card(
          child: ListTile(
              leading: const Icon(Icons.error_outline),
              title: Text('方案 ${index + 1} 无法模拟'),
              subtitle: Text(r.error ?? 'DSL 无效')));
    final dynamicCount = r.unknown;
    return Card(
        child: Padding(
            padding: const EdgeInsets.all(14),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('方案 ${index + 1}',
                  style: Theme.of(context).textTheme.titleLarge),
              Wrap(spacing: 8, runSpacing: 4, children: [
                Chip(label: Text('${r.steps.length} 步')),
                Chip(label: Text('审批 ${r.review}')),
                Chip(label: Text('阻止 ${r.denied}')),
                if (dynamicCount > 0) Chip(label: Text('待实测 $dynamicCount')),
                Chip(label: Text('TTL 合计 ${r.ttlMs} ms'))
              ]),
              for (int i = 0; i < r.steps.length; i++) ...[
                const Divider(),
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  CircleAvatar(
                      radius: 12,
                      child: Text('${i + 1}',
                          style: const TextStyle(fontSize: 12))),
                  const SizedBox(width: 9),
                  Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        Text(r.steps[i].action.verb,
                            style: Theme.of(context).textTheme.titleSmall),
                        Text(
                            '安全级别 ${r.steps[i].safety.level} · ${risk(r.steps[i])}',
                            style: TextStyle(
                                color: color(context, r.steps[i].kind))),
                        Text(r.steps[i].note),
                        if (r.steps[i].dynamic)
                          const Text('结果未知。运行时仍须经过应用安全检查和审批。')
                      ]))
                ])
              ],
              const SizedBox(height: 8),
              OutlinedButton.icon(
                  onPressed: () => widget.onUseDraft(r.source),
                  icon: const Icon(Icons.edit_note),
                  label: const Text('放入聊天草稿'))
            ])));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('方案模拟与风险推演')),
      body: SafeArea(
          child: ListView(padding: const EdgeInsets.all(16), children: [
        const Text('仅解析并评估候选方案，不访问手机屏幕、不执行操作、不调用模型。真实页面、密码框、页面变化和结果无法从静态输入确定。'),
        const SizedBox(height: 12),
        TextField(
            controller: package,
            decoration: const InputDecoration(
                labelText: '当前/目标应用包名（可选）',
                hintText: 'com.example.app',
                border: OutlineInputBorder())),
        const SizedBox(height: 12),
        for (int i = 0; i < fields.length; i++)
          Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: TextField(
                  controller: fields[i],
                  minLines: 3,
                  maxLines: 8,
                  maxLength: 4000,
                  decoration: InputDecoration(
                      labelText: '候选方案 ${i + 1}（最多 10 步）',
                      hintText: 'tap "安全设置" ; shot',
                      border: const OutlineInputBorder(),
                      suffixIcon: fields.length > 2
                          ? IconButton(
                              tooltip: '移除方案',
                              onPressed: () => remove(i),
                              icon: const Icon(Icons.close))
                          : null))),
        Row(children: [
          if (fields.length < 3)
            TextButton.icon(
                onPressed: add,
                icon: const Icon(Icons.add),
                label: const Text('增加方案')),
          const Spacer(),
          FilledButton.icon(
              onPressed: simulate,
              icon: const Icon(Icons.analytics_outlined),
              label: const Text('模拟比较'))
        ]),
        if (ran) ...[
          const SizedBox(height: 16),
          const Text('风险和审批统计用于比较候选方案，不预测实际成功率。实际执行时会重新读取屏幕并运行安全检查。'),
          for (int i = 0; i < reports.length; i++) alternative(i, reports[i])
        ]
      ])));
}
