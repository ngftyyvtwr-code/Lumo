import 'package:material_ui/material_ui.dart';
import '../action_history.dart';
import '../models.dart';
import '../scene_atlas.dart';
import '../store.dart';

class AtlasPage extends StatefulWidget {
  final AppStore store;
  final ChatSession session;
  const AtlasPage({super.key, required this.store, required this.session});
  @override
  State<AtlasPage> createState() => _AtlasPageState();
}

class _AtlasPageState extends State<AtlasPage> {
  Evidence? filter;
  static const labels = {
    Evidence.explicit: '直接记录',
    Evidence.inferred: '推测',
    Evidence.missing: '来源失效'
  };
  void inspect(SceneLink link) {
    showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        useSafeArea: true,
        builder: (ctx) => SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(labels[link.evidence]!,
                  style: Theme.of(ctx).textTheme.labelLarge),
              Text('${link.from} → ${link.to}',
                  style: Theme.of(ctx).textTheme.titleLarge),
              const Divider(),
              SelectableText(link.source),
              if (link.detail.isNotEmpty) ...[
                const SizedBox(height: 12),
                SelectableText(link.detail)
              ]
            ])));
  }

  Widget graph() {
    final atlas = SceneAtlas.build(widget.store, widget.session);
    final links = atlas.links
        .where((l) => filter == null || l.evidence == filter)
        .toList();
    return ListView.builder(
        padding: const EdgeInsets.all(14),
        itemCount: links.length + 1,
        itemBuilder: (context, i) {
          if (i == 0)
            return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${atlas.active} 个进行中计划 · ${atlas.links.length} 条关系',
                      style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 6),
                  const Text(
                      '根据当前会话、关联计划、手动计划与检查点在本机生成。最近 40 条用户消息参与主题分析。用 #标签 关联内容，点开关系可查看依据。'),
                  Wrap(spacing: 6, children: [
                    for (final item in <Evidence?>[null, ...Evidence.values])
                      ChoiceChip(
                          label: Text(labels[item] ?? '全部'),
                          selected: filter == item,
                          onSelected: (_) => setState(() => filter = item))
                  ]),
                  if (links.isEmpty)
                    const Padding(
                        padding: EdgeInsets.symmetric(vertical: 28),
                        child: Text('没有匹配的关系。可以在长期计划里添加 #项目名。'))
                ]);
          final link = links[i - 1];
          return Card(
              child: ListTile(
                  onTap: () => inspect(link),
                  leading: Icon(switch (link.evidence) {
                    Evidence.explicit => Icons.link,
                    Evidence.inferred => Icons.help_outline,
                    Evidence.missing => Icons.link_off
                  }),
                  title: Text(link.from,
                      maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: Text(
                      '${link.relation} → ${link.to}\n${labels[link.evidence]}',
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis),
                  trailing: const Icon(Icons.chevron_right)));
        });
  }

  Widget history() {
    final records = actionHistory.records;
    return ListView.builder(
        itemCount: records.length + 1,
        itemBuilder: (context, i) {
          if (i == 0)
            return Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                          '本次应用运行中最近 200 条流程回执与工具审批。编号仅用于本次运行。已授权只表示允许执行。'),
                      const Text('E00 成功 · E11 取消 · E12 权限拒绝 · E07 执行异常'),
                      Row(children: [
                        TextButton(
                            onPressed: () => setState(() {}),
                            child: const Text('刷新')),
                        TextButton(
                            onPressed: records.isEmpty
                                ? null
                                : () => setState(actionHistory.clear),
                            child: const Text('清空记录'))
                      ]),
                      if (records.isEmpty) const Text('还没有操作记录。')
                    ]));
          final r = records[i - 1];
          return ListTile(
              title: Text(r.label),
              subtitle: Text(r.time.toLocal().toString().split('.').first));
        });
  }

  @override
  Widget build(BuildContext context) => DefaultTabController(
      length: 2,
      child: Scaffold(
          appBar: AppBar(
              title: const Text('场景图谱与操作记录'),
              bottom:
                  const TabBar(tabs: [Tab(text: '场景关系'), Tab(text: '操作记录')])),
          body: SafeArea(
              child: TabBarView(children: [
            ListenableBuilder(
                listenable: widget.store, builder: (_, __) => graph()),
            history()
          ]))));
}
