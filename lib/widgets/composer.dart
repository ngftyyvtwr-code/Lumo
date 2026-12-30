import 'dart:io';

import 'package:material_ui/material_ui.dart';

class Composer extends StatelessWidget {
  final TextEditingController controller;
  final FocusNode focusNode;
  final List<String> images;
  final bool busy;
  final bool paused;
  final VoidCallback? onTogglePause;
  final VoidCallback? onOpenSkills;
  final VoidCallback onPickImage;
  final void Function(String path) onRemoveImage;
  final VoidCallback onSend;
  final VoidCallback? onVoiceInput;
  final bool voiceInputBusy;
  final bool optimizingPrompt;
  final VoidCallback? onOptimizePrompt;

  /// 停止回调，携带具体触发来源（区分顶部状态条与右下角停止圆钮，便于排查误触）
  final void Function(String source) onStop;
  final String hint;

  /// 思考强度：auto | none | low | medium | high
  final String thinkingEffort;
  final bool thinkingExpanded;
  final VoidCallback onToggleThinking;
  final void Function(String value) onSelectThinking;

  const Composer({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.images,
    required this.busy,
    this.paused = false,
    this.onTogglePause,
    this.onOpenSkills,
    required this.onPickImage,
    required this.onRemoveImage,
    required this.onSend,
    this.onVoiceInput,
    this.voiceInputBusy = false,
    this.optimizingPrompt = false,
    this.onOptimizePrompt,
    required this.onStop,
    required this.thinkingEffort,
    required this.thinkingExpanded,
    required this.onToggleThinking,
    required this.onSelectThinking,
    this.hint = '给Lumo发消息…',
  });

  static const List<(String, String)> _effortOptions = [
    ('auto', '自动'),
    ('none', '关闭'),
    ('low', '低'),
    ('medium', '中'),
    ('high', '高'),
  ];

  String get _effortLabel {
    for (final e in _effortOptions) {
      if (e.$1 == thinkingEffort) return e.$2;
    }
    return '自动';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (busy)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 2, 2, 8),
              child: Row(
                children: [
                  Icon(
                      paused
                          ? Icons.pause_circle_filled_rounded
                          : Icons.bolt_rounded,
                      size: 16,
                      color: paused ? Colors.orange : scheme.primary),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      paused ? '已暂停 · 可发消息插话' : '运行中 · 发消息可插话',
                      style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                          fontWeight: FontWeight.w500),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (onOpenSkills != null) ...[
                    const SizedBox(width: 8),
                    _statusChip(
                      label: '技能',
                      bg: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
                      fg: scheme.onSurfaceVariant,
                      onTap: onOpenSkills!,
                    ),
                  ],
                  const Spacer(),
                  if (onTogglePause != null) ...[
                    _statusChip(
                      label: paused ? '继续' : '暂停',
                      bg: scheme.primary.withValues(alpha: 0.12),
                      fg: scheme.primary,
                      onTap: onTogglePause!,
                    ),
                    const SizedBox(width: 10),
                  ],
                  _statusChip(
                    label: '停止',
                    bg: const Color(0xFFE5484D).withValues(alpha: 0.13),
                    fg: const Color(0xFFE5484D),
                    onTap: () => onStop('输入框上方状态条「停止」按钮'),
                  ),
                ],
              ),
            ),
          if (images.isNotEmpty)
            SizedBox(
              height: 70,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: images.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (context, i) => Stack(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: Image.file(File(images[i]),
                          width: 66, height: 66, fit: BoxFit.cover),
                    ),
                    Positioned(
                      right: 0,
                      top: 0,
                      child: GestureDetector(
                        onTap: () => onRemoveImage(images[i]),
                        child: Container(
                          decoration: const BoxDecoration(
                            color: Colors.black54,
                            shape: BoxShape.circle,
                          ),
                          padding: const EdgeInsets.all(2),
                          child: const Icon(Icons.close,
                              size: 13, color: Colors.white),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          Container(
            decoration: BoxDecoration(
              color: dark ? const Color(0xFF111111) : Colors.white,
              borderRadius: BorderRadius.circular(26),
              border: Border.all(
                color: scheme.primary.withValues(alpha: 0.12),
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: dark ? 0.28 : 0.05),
                  blurRadius: 18,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            padding: const EdgeInsets.fromLTRB(6, 4, 6, 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                IconButton(
                  onPressed: onPickImage,
                  icon: Icon(Icons.add_photo_alternate_outlined,
                      color: scheme.onSurfaceVariant, size: 22),
                  tooltip: '添加图片',
                ),
                if (onOptimizePrompt != null &&
                    MediaQuery.sizeOf(context).width < 440)
                  IconButton(
                    tooltip: optimizingPrompt ? '优化中' : '优化提示词',
                    onPressed: optimizingPrompt ? null : onOptimizePrompt,
                    icon: optimizingPrompt
                        ? const SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.auto_awesome_outlined, size: 19),
                  )
                else if (onOptimizePrompt != null)
                  TextButton.icon(
                    onPressed: optimizingPrompt ? null : onOptimizePrompt,
                    icon: optimizingPrompt
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Icon(Icons.auto_awesome_outlined,
                            color: scheme.onSurfaceVariant, size: 17),
                    label: Text(optimizingPrompt ? '优化中' : '优化'),
                    style: TextButton.styleFrom(
                      foregroundColor: scheme.onSurfaceVariant,
                      minimumSize: const Size(0, 40),
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      textStyle: const TextStyle(fontSize: 12),
                    ),
                  ),
                Expanded(
                  child: TextField(
                    controller: controller,
                    focusNode: focusNode,
                    minLines: 1,
                    maxLines: 5,
                    textInputAction:
                        busy ? TextInputAction.send : TextInputAction.newline,
                    onSubmitted: (_) {
                      if (busy) onSend();
                    },
                    style: const TextStyle(fontSize: 15.5, height: 1.45),
                    decoration: InputDecoration(
                      hintText: busy ? '输入纠偏指令，点右侧按钮或回车插话…' : hint,
                      hintStyle: TextStyle(
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                        fontSize: 14.5,
                      ),
                      border: InputBorder.none,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                  ),
                ),
                if (onVoiceInput != null)
                  IconButton(
                    tooltip: voiceInputBusy ? '正在打开语音识别' : '语音输入',
                    onPressed: voiceInputBusy ? null : onVoiceInput,
                    icon: voiceInputBusy
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Icon(Icons.mic_none_rounded,
                            color: scheme.onSurfaceVariant),
                  ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 2, left: 4),
                  // 右下角永远是唯一一枚固定位置的圆钮：
                  // 空输入的运行态显示「停止」，一旦输入插话文字立即变为「发送插话」。
                  // 不再并排摆放停止+发送两枚紧贴圆钮，杜绝手指偏一点误触停止。
                  child: ValueListenableBuilder<TextEditingValue>(
                    valueListenable: controller,
                    builder: (context, val, _) {
                      final hasDraft =
                          val.text.trim().isNotEmpty || images.isNotEmpty;
                      if (busy && !hasDraft) {
                        return Tooltip(
                          message: '停止任务',
                          child: InkWell(
                            onTap: () => onStop('输入框右下角停止圆钮（空输入态）'),
                            customBorder: const CircleBorder(),
                            child: Container(
                              width: 40,
                              height: 40,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: const Color(0xFFE5484D)
                                    .withValues(alpha: 0.14),
                                border: Border.all(
                                  color: const Color(0xFFE5484D)
                                      .withValues(alpha: 0.45),
                                  width: 1.2,
                                ),
                              ),
                              child: const Icon(Icons.stop_rounded,
                                  color: Color(0xFFE5484D), size: 22),
                            ),
                          ),
                        );
                      }
                      return _buildSendCircle(scheme);
                    },
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          _thinkingBar(context),
        ],
      ),
    );
  }

  Widget _statusChip({
    required String label,
    required Color bg,
    required Color fg,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          constraints: const BoxConstraints(minHeight: 32, minWidth: 44),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: fg,
              height: 1.2,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSendCircle(ColorScheme scheme) {
    return GestureDetector(
      onTap: onSend,
      child: Tooltip(
        message: busy ? '发送插话指令' : '发送',
        child: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: scheme.primary,
          ),
          child: Icon(busy ? Icons.bolt_rounded : Icons.arrow_upward_rounded,
              color: scheme.onPrimary, size: 21),
        ),
      ),
    );
  }

  /// 输入框下方的「思考强度」选择：默认收纳成一个胶囊按钮，点一下展开选项，选完自动收起。
  Widget _thinkingBar(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.only(left: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: onToggleThinking,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.07),
                  borderRadius: BorderRadius.circular(16),
                  border:
                      Border.all(color: scheme.primary.withValues(alpha: 0.14)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.psychology_outlined,
                        size: 14, color: scheme.primary),
                    const SizedBox(width: 4),
                    Text(
                      '思考强度 · $_effortLabel',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: scheme.primary,
                      ),
                    ),
                    const SizedBox(width: 2),
                    Icon(
                        thinkingExpanded
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                        size: 16,
                        color: scheme.primary),
                  ],
                ),
              ),
            ),
            if (thinkingExpanded)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final opt in _effortOptions)
                      InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () => onSelectThinking(opt.$1),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(
                            color: thinkingEffort == opt.$1
                                ? scheme.primary
                                : scheme.primary.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Text(
                            opt.$2,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: thinkingEffort == opt.$1
                                  ? scheme.onPrimary
                                  : scheme.primary,
                            ),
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
