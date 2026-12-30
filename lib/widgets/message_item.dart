import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../api.dart' show shortText;
import '../models.dart';
import 'markdown_text.dart';

class MessageItem extends StatelessWidget {
  final ChatMessage message;
  final bool inHistory;
  final VoidCallback? onLongPress;
  const MessageItem(
      {super.key,
      required this.message,
      this.onLongPress,
      this.inHistory = false});

  @override
  Widget build(BuildContext context) {
    if (message.role == 'tool') return _toolResult(context);
    if (message.role == 'user') return _user(context);
    return _assistant(context);
  }

  Widget _user(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(left: 48, top: 6, bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (message.images.isNotEmpty || message.handoffPreviews.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.end,
                children: [
                  for (final data in message.handoffPreviews) _preview(data),
                  for (final p in message.images)
                    ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: Image.file(
                        File(p),
                        width: 96,
                        height: 96,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => Container(
                          width: 96,
                          height: 96,
                          color: scheme.surfaceContainerHighest,
                          child: const Icon(Icons.broken_image_outlined),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          if (message.content.trim().isNotEmpty)
            GestureDetector(
              onLongPress: onLongPress,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                decoration: BoxDecoration(
                  color: scheme.primary,
                  borderRadius: const BorderRadius.only(
                    topLeft: Radius.circular(20),
                    topRight: Radius.circular(20),
                    bottomLeft: Radius.circular(20),
                    bottomRight: Radius.circular(6),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(
                          alpha: scheme.brightness == Brightness.dark
                              ? 0.45
                              : 0.18),
                      blurRadius: 14,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: Text(
                  message.content,
                  style: TextStyle(
                    color: scheme.onPrimary,
                    fontSize: 15.5,
                    height: 1.5,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _preview(String data) {
    const unavailable = Icon(Icons.broken_image_outlined);
    try {
      return ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: Image.memory(base64Decode(data),
            width: 112,
            height: 112,
            fit: BoxFit.contain,
            semanticLabel: '接续图片预览',
            errorBuilder: (_, __, ___) => unavailable),
      );
    } on FormatException {
      return unavailable;
    }
  }

  Widget _assistant(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(right: 24, top: 4, bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!inHistory)
            Row(
              children: [
                Container(
                  width: 20,
                  height: 20,
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Icon(Icons.auto_awesome,
                      size: 12, color: scheme.onPrimary),
                ),
                const SizedBox(width: 8),
                Text(
                  message.streaming ? '正在生成…' : '助手',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          if (!inHistory) const SizedBox(height: 8),
          if (message.reasoning.trim().isNotEmpty) ...[
            _ReasoningBlock(message: message),
            const SizedBox(height: 8),
          ],
          if (message.content.trim().isEmpty && message.streaming)
            const _Typing()
          else if (message.content.trim().isNotEmpty)
            GestureDetector(
              onLongPress: onLongPress,
              child: MarkdownText(message.content),
            ),
          if (message.toolCall != null) ...[
            const SizedBox(height: 10),
            _toolCard(context, message.toolCall!, message.toolStatus),
          ],
        ],
      ),
    );
  }

  Widget _toolCard(BuildContext context, ToolCallInfo call, String? status) {
    final scheme = Theme.of(context).colorScheme;
    final (label, color, icon) = switch (status) {
      'interrupted' => ('结果未知', scheme.error, Icons.warning_amber_rounded),
      'executing' => ('准备执行', scheme.primary, Icons.hourglass_top),
      'allowed' => ('已允许', const Color(0xFF2E9E6B), Icons.check_circle_outline),
      'denied' => ('已拒绝', scheme.error, Icons.block_outlined),
      _ => ('待批准', const Color(0xFFE08A00), Icons.lock_clock),
    };
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: scheme.primary.withValues(alpha: 0.16)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.build_circle_outlined,
                  size: 16, color: scheme.primary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '工具调用 · ${call.name}',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: scheme.primary,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 11, color: color),
                    const SizedBox(width: 3),
                    Text(label,
                        style: TextStyle(
                            fontSize: 10.5,
                            color: color,
                            fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
            ],
          ),
          if (call.prettyArgs.trim().isNotEmpty &&
              call.prettyArgs.trim() != '{}') ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: scheme.surface.withValues(alpha: 0.7),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                shortText(call.prettyArgs, 600),
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 11.5,
                  height: 1.5,
                  color: scheme.onSurface.withValues(alpha: 0.75),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _toolResult(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(left: 4, right: 24, bottom: 10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.terminal_rounded,
                size: 14, color: scheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                shortText(message.content, 220),
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.45,
                  fontFamily: 'monospace',
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 可折叠的「思考过程」块：默认收起，只显示一行标题和字数，点开看模型的推理文本。
class _ReasoningBlock extends StatefulWidget {
  final ChatMessage message;
  const _ReasoningBlock({required this.message});

  @override
  State<_ReasoningBlock> createState() => _ReasoningBlockState();
}

class _ReasoningBlockState extends State<_ReasoningBlock> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final m = widget.message;
    final thinking = m.streaming && m.content.trim().isEmpty;
    final label = thinking ? '正在思考…' : '思考过程 · ${m.reasoning.trim().length} 字';
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: scheme.primary.withValues(alpha: 0.12)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              child: Row(
                children: [
                  Icon(Icons.psychology_outlined,
                      size: 14, color: scheme.primary),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      label,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: scheme.primary,
                      ),
                    ),
                  ),
                  Icon(
                      _open
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      size: 16,
                      color: scheme.primary),
                ],
              ),
            ),
          ),
          if (_open)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 9),
              child: Text(
                m.reasoning.trim(),
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.55,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Typing extends StatefulWidget {
  const _Typing();

  @override
  State<_Typing> createState() => _TypingState();
}

class _TypingState extends State<_Typing> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: 20,
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, _) {
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < 3; i++)
                Container(
                  margin: const EdgeInsets.only(right: 5),
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: scheme.primary.withValues(
                      alpha: 0.2 +
                          0.7 *
                              (1 -
                                  ((_c.value - i * 0.22).abs() % 1.0)
                                      .clamp(0.0, 1.0)),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
