import 'dart:convert';

import 'skills.dart';

enum VisualFlowKind {
  openApp('打开应用', '应用名或包名', true, '{{app}}'),
  wait('等待', '毫秒数', true, '600'),
  screenshot('截图', '当前画面', false, ''),
  tapText('点击文字', '精确文字或 {{target}}', true, '{{target}}'),
  typeText('输入文字', '文字或 {{text}}', true, '{{text}}'),
  key('按键', '例如 ENTER 或 BACK', true, 'ENTER');

  final String label;
  final String hint;
  final bool needsValue;
  final String defaultValue;

  const VisualFlowKind(
      this.label, this.hint, this.needsValue, this.defaultValue);
}

class VisualFlowStep {
  static int _nextId = 0;

  final int id = _nextId++;
  VisualFlowKind kind;
  String value;

  VisualFlowStep(this.kind, this.value);

  String toDsl() {
    final v = value.trim();
    final quoted = jsonEncode(v);
    return switch (kind) {
      VisualFlowKind.openApp => 'open $quoted ttl=8000',
      VisualFlowKind.wait => 'wait $v',
      VisualFlowKind.screenshot => 'shot ttl=4000',
      VisualFlowKind.tapText => 'tap $quoted',
      VisualFlowKind.typeText => 'type $quoted',
      VisualFlowKind.key => 'key ${v.toUpperCase()}',
    };
  }
}

/// Controlled local Chinese input. Unrecognized clauses fail as a whole.
/// The result is editable and is never dispatched by the compiler.
class FlowCompiler {
  static List<VisualFlowStep> compile(String input) {
    if (input.trim().isEmpty ||
        input.length > 1000 ||
        input.contains('{{') ||
        input.contains('}}')) {
      throw const FormatException('请用 1 至 1000 字描述流程，不要加入模板代码');
    }
    final parts = _clauses(input);
    if (parts.isEmpty || parts.length > 10)
      throw const FormatException('每个流程需要 1 到 10 步');
    final steps = <VisualFlowStep>[];
    for (var i = 0; i < parts.length; i++) {
      final step = _parse(parts[i]);
      if (step == null)
        throw FormatException('第 ${i + 1} 步不明确。支持打开应用、等待、截图、点击文字、输入和返回');
      steps.add(step);
    }
    final dsl = steps.map((step) => step.toDsl()).join(' ; ');
    final err =
        validateSkillDefinition(name: 'local-flow', dsl: dsl, params: const {});
    if (err != null) throw const FormatException('生成的流程未通过本地校验');
    return steps;
  }

  static List<String> _clauses(String source) {
    final result = <String>[];
    final buf = StringBuffer();
    String? close;
    void flush() {
      final text = buf
          .toString()
          .trim()
          .replaceFirst(RegExp(r'^(?:先|然后|接着|最后|再)\s*'), '');
      if (text.isNotEmpty) result.add(text);
      buf.clear();
    }

    for (final char in source.split('')) {
      if (close != null) {
        if (char == close) close = null;
        buf.write(char);
      } else if (char == '“' || char == '"' || char == '「') {
        close = char == '“'
            ? '”'
            : char == '「'
                ? '」'
                : '"';
        buf.write(char);
      } else if ('，,。；;\n'.contains(char)) {
        flush();
      } else {
        buf.write(char);
      }
    }
    if (close != null) throw const FormatException('文字引号没有闭合');
    flush();
    return result;
  }

  static VisualFlowStep? _parse(String clause) {
    if (const {'返回', '返回上一级', '按返回键'}.contains(clause)) {
      return VisualFlowStep(VisualFlowKind.key, 'BACK');
    }
    if (const {'回到桌面', '返回桌面', '回到主屏幕'}.contains(clause)) {
      return VisualFlowStep(VisualFlowKind.key, 'HOME');
    }
    if (const {'截图', '截屏', '截取屏幕', '拍一张截图'}.contains(clause)) {
      return VisualFlowStep(VisualFlowKind.screenshot, '');
    }
    if (const {'等半秒', '等待半秒'}.contains(clause)) {
      return VisualFlowStep(VisualFlowKind.wait, '500');
    }
    final wait =
        RegExp(r'^等待?\s*(\d{1,4}(?:\.\d{1,3})?)\s*(毫秒|秒)$').firstMatch(clause);
    if (wait != null) {
      final ms = double.parse(wait[1]!) * (wait[2] == '秒' ? 1000 : 1);
      if (ms < 1 || ms > 5000 || ms != ms.roundToDouble()) {
        throw const FormatException('请等待 1 至 5000 个整毫秒');
      }
      return VisualFlowStep(VisualFlowKind.wait, ms.round().toString());
    }
    final open =
        RegExp(r'^(?:打开|启动)\s*([\w.\u4e00-\u9fff]{1,100})$').firstMatch(clause);
    if (open != null) {
      final app = open[1]!;
      if (RegExp('然后|接着|并且|并点击|并发送|后点击|再点击|并输入|后输入|后返回').hasMatch(app))
        return null;
      return VisualFlowStep(
          VisualFlowKind.openApp,
          const {'设置', '系统设置', '手机设置'}.contains(app)
              ? 'com.android.settings'
              : app);
    }
    final text =
        RegExp(r'^(点击(?:文字)?|输入(?:文字)?)\s*(?:"([^"]+)"|“([^“”]+)”|「([^「」]+)」)$')
            .firstMatch(clause);
    if (text != null) {
      final value = text[2] ?? text[3] ?? text[4]!;
      if (value.trim().isEmpty ||
          value.length > 200 ||
          RegExp(r'[\x00-\x1f]').hasMatch(value)) return null;
      return VisualFlowStep(
          text[1]!.startsWith('点击')
              ? VisualFlowKind.tapText
              : VisualFlowKind.typeText,
          value);
    }
    return null;
  }
}
