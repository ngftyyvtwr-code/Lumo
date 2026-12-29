/// 把本机 OCR（Android ScreenOcr.recognize 返回的 JSON 字符串）格式化成纯文本模型能读的「截图文字回执」。
/// 纯函数，便于单元测试。
library;

import 'dart:convert';

/// [rawOcr]：`{ok, lines:[{t,x,y}], text, chars, truncated}` 或 `{ok:false, error}`。
/// [ox]/[oy]：截图若经过裁剪（shot rect），图片坐标换算成屏幕坐标要加的偏移。
String formatOcrReceipt(String rawOcr, {int ox = 0, int oy = 0}) {
  Map<String, dynamic> m = const {};
  try {
    final d = jsonDecode(rawOcr);
    if (d is Map) m = Map<String, dynamic>.from(d);
  } catch (_) {}
  if (m['ok'] != true) {
    final rawError = m['error'];
    final err = rawError is String && rawError.trim().isNotEmpty
        ? rawError
        : '本机文字识别不可用';
    return '〔OCR 不可用〕$err（当前模型不支持图片输入，看不到截图内容）';
  }
  final rawLines = m['lines'];
  final lines = rawLines is List ? rawLines : const [];
  final buf = StringBuffer();
  var n = 0;
  for (final e in lines) {
    if (e is! Map) continue;
    final t = (e['t'] ?? '').toString().trim();
    if (t.isEmpty) continue;
    n++;
    final x = (e['x'] is num ? (e['x'] as num).toInt() : 0) + ox;
    final y = (e['y'] is num ? (e['y'] as num).toInt() : 0) + oy;
    buf.writeln('$n. ($x,$y) $t');
  }
  if (n == 0) {
    return '〔OCR 未识别到文字〕截图里没有可识别的文字（可能是纯图标/游戏画面）；当前模型不支持图片输入，看不到图像内容。'
        '可改用 done 说明，或到设置里换用支持图片输入的模型。';
  }
  final coordHint = (ox != 0 || oy != 0)
      ? '坐标是该行文字中心点在屏幕上的大致位置（已加裁剪偏移 ($ox,$oy)）'
      : '坐标是该行文字中心点在屏幕上的大致位置，可直接 tap (x,y)';
  final trunc = m['truncated'] == true ? '；文字过长已截断，只保留前面的行' : '';
  return '〔本机 OCR 文字（$n 行；$coordHint；个别字词可能识别有误，请按上下文理解$trunc）〕\n$buf';
}

/// OCR 结果里是否真的识别到了文字（用于提示词/日志判断，不参与业务逻辑）。
bool ocrHasText(String rawOcr) {
  try {
    final d = jsonDecode(rawOcr);
    if (d is Map && d['ok'] == true) {
      final lines = d['lines'];
      return lines is List && lines.isNotEmpty;
    }
  } catch (_) {}
  return false;
}
