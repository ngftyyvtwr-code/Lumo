import 'models.dart';
import 'store.dart';

enum Evidence { explicit, inferred, missing }

class SceneLink {
  final String from, relation, to, source, detail;
  final Evidence evidence;
  const SceneLink(this.from, this.relation, this.to, this.source, this.detail,
      this.evidence);
}

class SceneAtlas {
  final List<SceneLink> links;
  final int active;
  SceneAtlas(this.links, this.active);

  static SceneAtlas build(AppStore store, ChatSession session) {
    final links = <SceneLink>[];
    final messages = {
      for (final m in session.messages)
        if (m.role == 'user' && !m.streaming && m.content.trim().isNotEmpty)
          m.id: m
    };
    final topics = <String, Set<String>>{};
    void addTopics(String node, String text, String source) {
      for (final match
          in RegExp(r'#([A-Za-z0-9_一-龥-]{1,32})').allMatches(text).take(6)) {
        final tag = match.group(1)!.toLowerCase();
        final nodes = topics.putIfAbsent(tag, () => <String>{});
        if (!nodes.add(node)) continue;
        links.add(
            SceneLink(node, '提及', '#$tag', source, text, Evidence.explicit));
      }
    }

    var active = 0;
    for (final plan in store.taskPlans) {
      if (plan.sourceType == 'conversation' &&
          plan.sourceSessionId != session.id) continue;
      if (plan.status == 'active') active++;
      final name = '计划 · ${plan.title}';
      final source = '计划 ${plan.id}';
      final state = const {
            'planned': '计划中',
            'active': '进行中',
            'paused': '暂停',
            'done': '已完成'
          }[plan.status] ??
          '未知';
      links.add(SceneLink(
          name,
          '状态',
          state,
          source,
          [plan.details, plan.nextStep].where((s) => s.isNotEmpty).join('\n'),
          Evidence.explicit));
      if (plan.sourceType == 'conversation') {
        final msg = messages[plan.sourceMessageId];
        links.add(SceneLink(
            name,
            '来源',
            msg == null ? '原消息不可用' : '当前会话的用户消息',
            '消息 ${plan.sourceMessageId}',
            msg?.content ?? '无法从本会话找到对应的有效消息。',
            msg == null ? Evidence.missing : Evidence.explicit));
      }
      addTopics(name, '${plan.title} ${plan.details} ${plan.nextStep}', source);
    }
    for (final cp in store.checkpointsForSession(session.id)) {
      final valid = store.checkpointAvailable(cp);
      links.add(SceneLink(
          '检查点 v${cp.version}',
          '快照',
          valid ? '${cp.messageCount} 条消息' : '无法恢复',
          '检查点 ${cp.id}',
          cp.label,
          valid ? Evidence.explicit : Evidence.missing));
    }
    var index = messages.length;
    for (final msg in messages.values.toList().reversed.take(40)) {
      final name = '用户消息 ${index--}';
      final source = '消息 ${msg.id}';
      final t = msg.content.trim();
      addTopics(name, t, source);
      final intent = RegExp('提醒|计划|安排|日程|截止').hasMatch(t)
          ? '日程规划'
          : RegExp('比较|对比|区别|选哪个').hasMatch(t)
              ? '方案比较'
              : RegExp('打开|点击|启动').hasMatch(t)
                  ? '设备操作'
                  : null;
      if (intent != null)
        links.add(SceneLink(name, '可能涉及', intent, source, '根据关键词推测，未执行操作。\n$t',
            Evidence.inferred));
    }
    for (final entry in topics.entries) {
      final nodes = entry.value.toList();
      for (final other in nodes.skip(1)) {
        links.add(SceneLink(nodes.first, '可能相关', other, '共同标签 #${entry.key}',
            '仅依据同一标签推测，不能证明是同一个任务。', Evidence.inferred));
      }
    }
    return SceneAtlas(links, active);
  }
}
