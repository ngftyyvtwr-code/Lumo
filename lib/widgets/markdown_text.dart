import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';


/// 轻量 Markdown 渲染：代码块、标题、列表、引用、粗体、行内代码
class MarkdownText extends StatelessWidget {
  final String text;
  final bool selectable;
  const MarkdownText(this.text, {super.key, this.selectable = false});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final blocks = <Widget>[];
    final fence = RegExp(r'```([^\n`]*)\n([\s\S]*?)```');
    var last = 0;
    for (final m in fence.allMatches(text)) {
      if (m.start > last) {
        final part = text.substring(last, m.start);
        if (part.trim().isNotEmpty) {
          blocks.add(_blocks(context, part));
        }
      }
      blocks.add(_codeBlock(context, m.group(2) ?? '', m.group(1) ?? ''));
      last = m.end;
    }
    final tail = last == 0 ? text : text.substring(last);
    if (tail.trim().isNotEmpty) blocks.add(_blocks(context, tail));
    if (blocks.isEmpty) {
      return Text('', style: theme.textTheme.bodyMedium);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < blocks.length; i++) ...[
          if (i > 0) const SizedBox(height: 10),
          blocks[i],
        ],
      ],
    );
  }

  Widget _blocks(BuildContext context, String raw) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final base = theme.textTheme.bodyMedium!.copyWith(
      fontSize: 15.5,
      height: 1.65,
      color: scheme.onSurface.withValues(alpha: 0.92),
    );
    final lines = raw.split('\n');
    final widgets = <Widget>[];
    final buffer = <String>[];

    void flushParagraph() {
      if (buffer.isEmpty) return;
      final text = buffer.join('\n').trim();
      buffer.clear();
      if (text.isEmpty) return;
      widgets.add(RichText(
        textScaler: MediaQuery.textScalerOf(context),
        text: TextSpan(children: _inline(text, base, scheme)),
        textAlign: TextAlign.start,
      ));
    }

    for (final line in lines) {
      final t = line.trimRight();
      final trimmed = t.trim();
      if (trimmed.isEmpty) {
        flushParagraph();
        widgets.add(const SizedBox(height: 4));
        continue;
      }
      final heading = RegExp(r'^(#{1,6})(?:[ \t]+|$)').firstMatch(trimmed);
      if (heading != null) {
        flushParagraph();
        final level = heading.group(1)!.length;
        final title = trimmed.substring(heading.end);
        widgets.add(Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 2),
          child: Text(
            title,
            style: base.copyWith(
              fontSize: level <= 2 ? 19 : 17,
              fontWeight: FontWeight.w700,
              height: 1.4,
            ),
          ),
        ));
        continue;
      }
      if (RegExp(r'^([-*•])\s+').hasMatch(trimmed)) {
        flushParagraph();
        final content = trimmed.replaceFirst(RegExp(r'^([-*•])\s+'), '');
        widgets.add(Padding(
          padding: const EdgeInsets.only(left: 2, top: 2, bottom: 2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 7, right: 8),
                child: Container(
                  width: 4,
                  height: 4,
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
              Expanded(
                child: RichText(
                  textScaler: MediaQuery.textScalerOf(context),
                  text: TextSpan(children: _inline(content, base, scheme)),
                ),
              ),
            ],
          ),
        ));
        continue;
      }
      if (RegExp(r'^\d+[.)]\s+').hasMatch(trimmed)) {
        flushParagraph();
        final numLabel = trimmed.split(RegExp(r'[.)]')).first;
        final content = trimmed.replaceFirst(RegExp(r'^\d+[.)]\s+'), '');
        widgets.add(LayoutBuilder(
          builder: (context, constraints) {
            final labelMaxWidth = constraints.maxWidth * 0.45;
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(
                    minWidth: labelMaxWidth.clamp(0.0, 20.0).toDouble(),
                    maxWidth: labelMaxWidth,
                  ),
                  child: Text(
                    numLabel,
                    style: base.copyWith(
                        fontWeight: FontWeight.w600, color: scheme.primary),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: RichText(
                    textScaler: MediaQuery.textScalerOf(context),
                    text: TextSpan(children: _inline(content, base, scheme)),
                  ),
                ),
              ],
            );
          },
        ));
        continue;
      }
      if (trimmed.startsWith('>')) {
        flushParagraph();
        final content = trimmed.replaceFirst(RegExp(r'^>\s*'), '');
        widgets.add(Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          decoration: BoxDecoration(
            color: scheme.primary.withValues(alpha: 0.06),
            border: Border(left: BorderSide(color: scheme.primary, width: 3)),
            borderRadius: BorderRadius.circular(6),
          ),
          child: RichText(
            textScaler: MediaQuery.textScalerOf(context),
            text: TextSpan(
                children: _inline(content, base.copyWith(height: 1.5), scheme)),
          ),
        ));
        continue;
      }
      buffer.add(t);
    }
    flushParagraph();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < widgets.length; i++) ...[
          if (i > 0) const SizedBox(height: 2),
          widgets[i],
        ],
      ],
    );
  }

  List<InlineSpan> _inline(String s, TextStyle base, ColorScheme scheme) {
    final spans = <InlineSpan>[];
    final re = RegExp(r'(\*\*[^*\n]+\*\*|`[^`\n]+`)');
    var last = 0;
    for (final m in re.allMatches(s)) {
      if (m.start > last) {
        spans.add(TextSpan(text: s.substring(last, m.start), style: base));
      }
      final token = m.group(0)!;
      if (token.startsWith('**')) {
        spans.add(TextSpan(
          text: token.substring(2, token.length - 2),
          style: base.copyWith(fontWeight: FontWeight.w700),
        ));
      } else {
        spans.add(TextSpan(
          text: ' ${token.substring(1, token.length - 1)} ',
          style: base.copyWith(
            fontFamily: 'monospace',
            fontSize: (base.fontSize ?? 15) - 0.8,
            backgroundColor: scheme.primary.withValues(alpha: 0.09),
            color: scheme.primary,
          ),
        ));
      }
      last = m.end;
    }
    if (last < s.length) {
      spans.add(TextSpan(text: s.substring(last), style: base));
    }
    return spans;
  }

  Widget _codeBlock(BuildContext context, String code, String lang) {
    final theme = Theme.of(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: Container(
        decoration: BoxDecoration(
          color: theme.brightness == Brightness.dark
              ? const Color(0xFF0C0B11)
              : const Color(0xFF1E1C2A),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(14, 8, 6, 4),
              child: Row(
                children: [
                  Text(
                    lang.isEmpty ? 'code' : lang,
                    style: const TextStyle(
                      color: Color(0xFF9C97B8),
                      fontSize: 11,
                      fontFamily: 'monospace',
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    iconSize: 16,
                    icon: const Icon(Icons.copy_rounded,
                        color: Color(0xFF9C97B8)),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: code));
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('代码已复制')),
                      );
                    },
                  ),
                ],
              ),
            ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
              child: Text(
                code,
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 13,
                  height: 1.55,
                  color: Color(0xFFE8E5F5),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}