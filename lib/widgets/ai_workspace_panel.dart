import 'package:material_ui/material_ui.dart';

/// AI 工作区只显示任务状态和控制项；聊天输入固定留在主工作区。
class AiWorkspacePanel extends StatelessWidget {
  final String modelLabel;
  final String permissionLabel;
  final bool taskRunning;
  final bool taskPaused;
  final String taskProgress;
  final bool taskMiniWindowEnabled;
  final bool systemIslandEnabled;
  final VoidCallback? onTogglePause;
  final VoidCallback? onStop;
  final VoidCallback? onCompare;
  final VoidCallback? onAtlas;
  final VoidCallback? onDream;
  final VoidCallback? onCounterfactual;
  final VoidCallback? onP2Capabilities;

  const AiWorkspacePanel({
    super.key,
    required this.modelLabel,
    required this.permissionLabel,
    required this.taskRunning,
    required this.taskPaused,
    required this.taskProgress,
    required this.taskMiniWindowEnabled,
    required this.systemIslandEnabled,
    this.onTogglePause,
    this.onStop,
    this.onCompare,
    this.onAtlas,
    this.onDream,
    this.onCounterfactual,
    this.onP2Capabilities,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      color: scheme.surfaceContainerLow,
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.auto_awesome_outlined, color: scheme.primary),
                  const SizedBox(width: 8),
                  Text('AI 工作区',
                      style: Theme.of(context).textTheme.titleMedium),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '查看当前 AI 任务与运行设置。文字输入只在主工作区，避免两个输入框抢焦点。',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (onAtlas != null)
                OutlinedButton.icon(
                  onPressed: onAtlas,
                  icon: const Icon(Icons.hub_outlined),
                  label: const Text('场景图谱与操作记录'),
                ),
              if (onCompare != null)
                OutlinedButton.icon(
                  onPressed: onCompare,
                  icon: const Icon(Icons.compare_arrows),
                  label: const Text('多模型比较与协商'),
                ),
              if (onDream != null)
                OutlinedButton.icon(
                  onPressed: onDream,
                  icon: const Icon(Icons.nightlight_outlined),
                  label: const Text('空闲整理与实验报告'),
                ),
              if (onCounterfactual != null)
                OutlinedButton.icon(
                  onPressed: onCounterfactual,
                  icon: const Icon(Icons.account_tree_outlined),
                  label: const Text('方案模拟与风险推演'),
                ),
              if (onP2Capabilities != null)
                OutlinedButton.icon(
                  onPressed: onP2Capabilities,
                  icon: const Icon(Icons.science_outlined),
                  label: const Text('P2 认知能力实验室'),
                ),
              const SizedBox(height: 16),
              _InfoTile(
                icon: Icons.smart_toy_outlined,
                title: '模型渠道',
                value: modelLabel,
              ),
              const SizedBox(height: 8),
              _InfoTile(
                icon: Icons.shield_outlined,
                title: '当前权限',
                value: permissionLabel,
              ),
              const SizedBox(height: 12),
              Card(
                margin: EdgeInsets.zero,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            taskRunning
                                ? (taskPaused
                                    ? Icons.pause_circle_outline
                                    : Icons.sync_rounded)
                                : Icons.check_circle_outline,
                            size: 19,
                            color: taskRunning
                                ? scheme.primary
                                : scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              taskRunning
                                  ? (taskPaused ? '任务已暂停' : '任务运行中')
                                  : '当前没有运行任务',
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                          ),
                        ],
                      ),
                      if (taskRunning) ...[
                        const SizedBox(height: 10),
                        LinearProgressIndicator(
                          minHeight: 3,
                          value: taskPaused ? 0 : null,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          taskProgress,
                          maxLines: 4,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            OutlinedButton.icon(
                              onPressed: onTogglePause,
                              icon: Icon(taskPaused
                                  ? Icons.play_arrow_rounded
                                  : Icons.pause_rounded),
                              label: Text(taskPaused ? '继续' : '暂停'),
                            ),
                            FilledButton.tonalIcon(
                              onPressed: onStop,
                              icon: const Icon(Icons.stop_rounded),
                              label: const Text('停止'),
                            ),
                          ],
                        ),
                      ] else ...[
                        const SizedBox(height: 6),
                        Text(
                          '在主工作区输入任务；审批会在原对话和已启用的任务窗中呈现。',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              _InfoTile(
                icon: Icons.picture_in_picture_alt_outlined,
                title: 'Lumo 任务小窗',
                value: taskMiniWindowEnabled ? '已启用' : '关闭',
              ),
              const SizedBox(height: 8),
              _InfoTile(
                icon: Icons.notifications_active_outlined,
                title: '系统超级岛',
                value: systemIslandEnabled ? '由 HyperOS 决定是否显示' : '已关闭',
              ),
              const SizedBox(height: 10),
              Text(
                '任务小窗需要 Android 悬浮窗权限与前台服务；系统超级岛由设备和系统授权决定。',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _InfoTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String value;

  const _InfoTile({
    required this.icon,
    required this.title,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Icon(icon, size: 19, color: scheme.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: Theme.of(context).textTheme.labelMedium),
                  const SizedBox(height: 2),
                  Text(
                    value,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall,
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
