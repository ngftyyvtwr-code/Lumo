import 'editor_dialog.dart';
import 'package:material_ui/material_ui.dart';

import '../models.dart';
import '../store.dart';

class HorizonPage extends StatefulWidget {
  final AppStore store;
  final ChatSession currentSession;
  final ValueChanged<ChatSession>? onOpenSession;

  const HorizonPage({
    super.key,
    required this.store,
    required this.currentSession,
    this.onOpenSession,
  });

  @override
  State<HorizonPage> createState() => _HorizonPageState();
}

class _HorizonPageState extends State<HorizonPage> {
  String _time(int millis) {
    final t = DateTime.fromMillisecondsSinceEpoch(millis);
    return '${t.month}-${t.day} ${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  }

  String _statusLabel(String status) => switch (status) {
        'active' => '进行中',
        'paused' => '已暂停',
        'done' => '已完成',
        _ => '计划中',
      };

  Future<void> _createPlan() async {
    final title = TextEditingController();
    final details = TextEditingController();
    final nextStep = TextEditingController();
    ChatMessage? lastUser;
    for (final message in widget.currentSession.messages.reversed) {
      if (message.role == 'user' && message.content.trim().isNotEmpty) {
        lastUser = message;
        break;
      }
    }
    var linkSource = false;
    final result = await showEditorDialog<Map<String, dynamic>>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('创建长期计划'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: title,
                  autofocus: true,
                  maxLength: 100,
                  decoration: const InputDecoration(labelText: '目标'),
                ),
                if (lastUser != null)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: linkSource,
                    onChanged: (value) =>
                        setDialogState(() => linkSource = value ?? false),
                    title: const Text('引用当前会话最后一条用户消息'),
                    subtitle: Text(widget.currentSession.title,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                TextField(
                  controller: details,
                  maxLines: 3,
                  maxLength: 1000,
                  decoration: const InputDecoration(labelText: '背景与说明'),
                ),
                TextField(
                  controller: nextStep,
                  maxLength: 300,
                  decoration: const InputDecoration(labelText: '下一步行动'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(c).pop(),
                child: const Text('取消')),
            FilledButton(
                onPressed: () => Navigator.of(c).pop({
                      'title': title.text,
                      'details': details.text,
                      'nextStep': nextStep.text,
                      'linkSource': linkSource,
                    }),
                child: const Text('保存计划')),
          ],
        ),
      ),
    );
    if (result == null || !mounted) {
      title.dispose();
      details.dispose();
      nextStep.dispose();
      return;
    }
    final useSource = result['linkSource'] == true && lastUser != null;
    final sourceIndex =
        useSource ? widget.currentSession.messages.indexOf(lastUser) : -1;
    final plan = widget.store.createTaskPlan(
      title: (result['title'] ?? '').toString(),
      details: (result['details'] ?? '').toString(),
      nextStep: (result['nextStep'] ?? '').toString(),
      sourceType: useSource ? 'conversation' : 'manual',
      sourceLabel: useSource
          ? '会话“${widget.currentSession.title}” · 用户消息 ${sourceIndex + 1}'
          : '手动创建',
      sourceSessionId: useSource ? widget.currentSession.id : '',
      sourceMessageId: useSource ? lastUser.id : '',
    );
    title.dispose();
    details.dispose();
    nextStep.dispose();
    if (plan == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('计划未保存：标题不能为空或计划数量已达上限。')),
      );
    }
  }

  Future<void> _editNextStep(TaskPlan plan) async {
    final controller = TextEditingController(text: plan.nextStep);
    final ok = await showEditorDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('更新下一步'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 300,
          maxLines: 3,
          decoration: const InputDecoration(hintText: '写下一个具体动作'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(c).pop(false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.of(c).pop(true),
              child: const Text('保存')),
        ],
      ),
    );
    if (ok == true) {
      widget.store.updateTaskPlanNextStep(plan.id, controller.text);
    }
    controller.dispose();
  }

  Future<void> _removePlan(TaskPlan plan) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('删除“${plan.title}”？'),
        content: const Text('该计划及它的本地状态变更记录都会删除。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(c).pop(false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.of(c).pop(true),
              child: const Text('删除')),
        ],
      ),
    );
    if (ok == true) widget.store.removeTaskPlan(plan.id);
  }

  Future<void> _showSource(TaskPlan plan) async {
    final session = plan.sourceSessionId.isEmpty
        ? null
        : widget.store.sessionById(plan.sourceSessionId);
    ChatMessage? message;
    if (session != null && plan.sourceMessageId.isNotEmpty) {
      for (final item in session.messages) {
        if (item.id == plan.sourceMessageId) {
          message = item;
          break;
        }
      }
    }
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('计划来源'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(plan.sourceLabel),
              const SizedBox(height: 10),
              if (message != null)
                SelectableText(message.content)
              else if (plan.sourceType == 'conversation')
                const Text('来源消息不可用：会话可能已删除或内容已清除。')
              else
                const Text('该计划由用户在本机手动创建。'),
              if (plan.sourceMessageId.isNotEmpty) ...[
                const SizedBox(height: 10),
                SelectableText('消息 ID：${plan.sourceMessageId}',
                    style: Theme.of(context).textTheme.labelSmall),
              ],
            ],
          ),
        ),
        actions: [
          if (session != null && widget.onOpenSession != null)
            TextButton(
              onPressed: () {
                Navigator.of(c).pop();
                widget.onOpenSession!(session);
              },
              child: const Text('打开来源会话'),
            ),
          FilledButton(
              onPressed: () => Navigator.of(c).pop(), child: const Text('关闭')),
        ],
      ),
    );
  }

  Future<void> _showPlan(TaskPlan plan) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(plan.title, style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              Text(plan.details.isEmpty ? '没有补充说明。' : plan.details),
              const SizedBox(height: 12),
              Text('下一步：${plan.nextStep.isEmpty ? '尚未设置' : plan.nextStep}'),
              const SizedBox(height: 8),
              Text('来源：${plan.sourceLabel}'),
              Text('最近更新：${_time(plan.updatedAt)}'),
            ],
          ),
        ),
      ),
    );
  }

  List<_TimelineEvent> _timelineEvents() {
    final events = <_TimelineEvent>[];
    for (final plan in widget.store.taskPlans) {
      for (final event in plan.events) {
        events.add(_TimelineEvent(
          createdAt: event.createdAt,
          title: plan.title,
          detail: event.detail,
          kind: 'plan',
          sourceLabel: plan.sourceLabel,
          sourceSessionId: plan.sourceSessionId,
          sourceMessageId: plan.sourceMessageId,
        ));
      }
    }
    for (final checkpoint
        in widget.store.checkpointsForSession(widget.currentSession.id)) {
      events.add(_TimelineEvent(
        createdAt: checkpoint.createdAt,
        title: '检查点 v${checkpoint.version}',
        detail: '${checkpoint.label} · ${checkpoint.messageCount} 条消息',
        kind: 'checkpoint',
        sourceLabel: '会话“${checkpoint.sessionTitle}”',
        sourceSessionId: checkpoint.sessionId,
      ));
    }
    for (final message in widget.currentSession.messages) {
      if (message.role != 'user' && message.role != 'assistant') continue;
      final text = message.content.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (text.isEmpty || text.startsWith('〔Skydive 回执〕')) continue;
      events.add(_TimelineEvent(
        createdAt: message.time.millisecondsSinceEpoch,
        title: message.role == 'user' ? '用户消息' : 'Lumo 回复',
        detail: text.length > 180 ? '${text.substring(0, 180)}…' : text,
        kind: 'message',
        sourceLabel: '会话“${widget.currentSession.title}”',
        sourceSessionId: widget.currentSession.id,
        sourceMessageId: message.id,
      ));
    }
    events.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return events.take(300).toList();
  }

  Future<void> _showTimelineEvent(_TimelineEvent event) async {
    final sourceSession = event.sourceSessionId.isEmpty
        ? null
        : widget.store.sessionById(event.sourceSessionId);
    ChatMessage? sourceMessage;
    if (sourceSession != null && event.sourceMessageId.isNotEmpty) {
      for (final item in sourceSession.messages) {
        if (item.id == event.sourceMessageId) {
          sourceMessage = item;
          break;
        }
      }
    }
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(event.title, style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              Text(event.detail),
              const SizedBox(height: 10),
              Text('时间：${_time(event.createdAt)}'),
              if (event.sourceLabel.isNotEmpty) Text('来源：${event.sourceLabel}'),
              if (sourceMessage != null) ...[
                const SizedBox(height: 8),
                SelectableText(sourceMessage.content),
              ],
              if (sourceSession != null && widget.onOpenSession != null)
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: () {
                      Navigator.of(c).pop();
                      widget.onOpenSession!(sourceSession);
                    },
                    child: const Text('打开来源会话'),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => DefaultTabController(
        length: 2,
        child: AnimatedBuilder(
          animation: widget.store,
          builder: (context, _) => Scaffold(
            appBar: AppBar(
              title: const Text('Horizon / Compass'),
              bottom: const TabBar(
                tabs: [
                  Tab(text: '长期计划', icon: Icon(Icons.flag_outlined)),
                  Tab(text: '任务时间轴', icon: Icon(Icons.timeline_rounded)),
                ],
              ),
              actions: [
                IconButton(
                  tooltip: '新建长期计划',
                  onPressed: _createPlan,
                  icon: const Icon(Icons.add_task_rounded),
                ),
              ],
            ),
            body: TabBarView(
              children: [
                _plansTab(),
                _timelineTab(),
              ],
            ),
          ),
        ),
      );

  Widget _plansTab() {
    final plans = widget.store.taskPlans.toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    if (plans.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(28),
          child: Text('还没有长期计划。\n创建目标、下一步行动，并可引用当前会话作为来源。',
              textAlign: TextAlign.center),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 20),
      itemCount: plans.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final plan = plans[index];
        return Card(
          elevation: 0,
          margin: EdgeInsets.zero,
          child: ListTile(
            onTap: () => _showPlan(plan),
            leading: Icon(
              plan.status == 'done'
                  ? Icons.task_alt_rounded
                  : plan.status == 'active'
                      ? Icons.play_circle_outline_rounded
                      : Icons.flag_outlined,
              color: Theme.of(context).colorScheme.primary,
            ),
            title: Text(plan.title),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 4),
                Text('下一步：${plan.nextStep.isEmpty ? '尚未设置' : plan.nextStep}',
                    maxLines: 2, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 4),
                Text('来源：${plan.sourceLabel}',
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 6),
                Chip(
                  label: Text(_statusLabel(plan.status)),
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ],
            ),
            isThreeLine: true,
            trailing: PopupMenuButton<String>(
              tooltip: '计划操作',
              onSelected: (action) {
                if (action == 'next') {
                  _editNextStep(plan);
                } else if (action == 'source') {
                  _showSource(plan);
                } else if (action == 'delete') {
                  _removePlan(plan);
                } else if (action.startsWith('status:')) {
                  widget.store
                      .updateTaskPlanStatus(plan.id, action.substring(7));
                }
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'status:planned', child: Text('标记为计划中')),
                PopupMenuItem(value: 'status:active', child: Text('标记为进行中')),
                PopupMenuItem(value: 'status:paused', child: Text('标记为已暂停')),
                PopupMenuItem(value: 'status:done', child: Text('标记为已完成')),
                PopupMenuDivider(),
                PopupMenuItem(value: 'next', child: Text('更新下一步')),
                PopupMenuItem(value: 'source', child: Text('查看来源')),
                PopupMenuItem(value: 'delete', child: Text('删除计划')),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _timelineTab() {
    final events = _timelineEvents();
    if (events.isEmpty) {
      return const Center(child: Text('当前会话还没有时间轴事件。'));
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 20),
      itemCount: events.length,
      separatorBuilder: (_, __) => const SizedBox(height: 4),
      itemBuilder: (context, index) {
        final event = events[index];
        return ListTile(
          leading: Icon(switch (event.kind) {
            'plan' => Icons.flag_outlined,
            'checkpoint' => Icons.restore_rounded,
            _ => Icons.chat_bubble_outline_rounded,
          }),
          title:
              Text(event.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            '${_time(event.createdAt)} · ${event.detail}\n来源：${event.sourceLabel}',
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          isThreeLine: true,
          onTap: () => _showTimelineEvent(event),
        );
      },
    );
  }
}

class _TimelineEvent {
  final int createdAt;
  final String title;
  final String detail;
  final String kind;
  final String sourceLabel;
  final String sourceSessionId;
  final String sourceMessageId;

  const _TimelineEvent({
    required this.createdAt,
    required this.title,
    required this.detail,
    required this.kind,
    this.sourceLabel = '',
    this.sourceSessionId = '',
    this.sourceMessageId = '',
  });
}
