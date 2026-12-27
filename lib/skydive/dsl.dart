import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;

/// Android Skydive Action DSL v2 —— 词法 / 语法 / 语义解析器。
///
/// 规范要点（对应 docs: Android-Skydive-Action-DSL-v2.md 第 3、4 章）：
/// - 白名单动词：tap press swipe type key scroll open wait ask done noop；扩展动词：call（本地工具）、shot / screenshot（截图回传）
/// - selector：@nodeId / #"resource-id" / "精确文本" / ~"正则" / (x,y)
/// - modifier：ttl dur at hash expect retry dir step then
/// - 单批次 ≤ 8KB、动作数 ≤ 10、字符串 ≤ 2KB、不支持注释（# 只用于 resource selector）
/// - 重复 modifier 是语义错误（不做"后者覆盖前者"）
/// - 流式：frag 片段先预解析（不执行），commit 时校验 last=true 与 digest 后才算提交

const int kMaxBatchBytes = 8192;
const int kMaxActionsPerBatch = 10;
const int kMaxStringBytes = 2048;
const int kMaxRegexLength = 200;

/// 错误码（规范第 8 章）
class DslError implements Exception {
  final String code;
  final String message;
  final int? position;

  DslError(this.code, this.message, [this.position]);

  @override
  String toString() =>
      '$code $message${position != null ? '（位置 $position）' : ''}';
}

enum SelectorKind { node, resource, exactText, regex, coords }

class Selector {
  final SelectorKind kind;

  /// node: 节点 id（不含 @，如 n12）；resource: resource-id；exactText: 文本；regex: 正则
  final String value;
  final int? x;
  final int? y;

  const Selector.node(this.value)
      : kind = SelectorKind.node,
        x = null,
        y = null;

  const Selector.resource(this.value)
      : kind = SelectorKind.resource,
        x = null,
        y = null;

  const Selector.exactText(this.value)
      : kind = SelectorKind.exactText,
        x = null,
        y = null;

  const Selector.regex(this.value)
      : kind = SelectorKind.regex,
        x = null,
        y = null;

  const Selector.coords(this.x, this.y)
      : kind = SelectorKind.coords,
        value = '';

  String get display {
    switch (kind) {
      case SelectorKind.node:
        return '@$value';
      case SelectorKind.resource:
        return '#"$value"';
      case SelectorKind.exactText:
        return '"$value"';
      case SelectorKind.regex:
        return '~"$value"';
      case SelectorKind.coords:
        return '($x,$y)';
    }
  }

  Map<String, dynamic> toJson() => {
        'kind': kind.name,
        if (kind == SelectorKind.coords) 'x': x,
        if (kind == SelectorKind.coords) 'y': y,
        if (kind != SelectorKind.coords) 'value': value,
      };
}

/// 动词参数规格
class _VerbSpec {
  final int defaultTtl;
  final int maxTtl;
  final Set<String> modifiers;

  const _VerbSpec(this.defaultTtl, this.maxTtl, this.modifiers);
}

const Map<String, _VerbSpec> _verbSpecs = {
  'tap': _VerbSpec(700, 3000, {'ttl', 'at', 'hash', 'expect', 'retry'}),
  'press': _VerbSpec(700, 3000, {'dur', 'ttl', 'at', 'hash'}),
  'swipe': _VerbSpec(1000, 5000, {'dur', 'ttl', 'at', 'hash'}),
  'type': _VerbSpec(1000, 5000, {'ttl', 'at', 'hash', 'then'}),
  'key': _VerbSpec(1000, 5000, {'ttl'}),
  'scroll': _VerbSpec(1000, 5000, {'dir', 'step', 'ttl', 'at', 'hash'}),
  'open': _VerbSpec(2000, 10000, {'ttl'}),
  'wait': _VerbSpec(1000, 6000, {}),
  'ask': _VerbSpec(8000, 60000, {'ttl'}),
  'done': _VerbSpec(1000, 1000, {}),
  'noop': _VerbSpec(1000, 1000, {}),
  // 调用本地插件工具（如 NetPen 插件 netpen_*），不走屏幕操作
  'call': _VerbSpec(30000, 120000, {'ttl'}),
  // 截图回传（Skydive DSL 扩展动词，对应规范附录 B「视觉补充（按需）」）：
  // 截当前屏幕并存成 JPEG，回执带回图片路径/尺寸/seq/hash，并作为图片附给模型；
  // rect=(x1,y1,x2,y2) 可选，只截屏幕上的这一块（局部放大看手牌/小字）。
  'shot': _VerbSpec(3000, 10000, {'ttl', 'rect'}),
  'screenshot': _VerbSpec(3000, 10000, {'ttl', 'rect'}),
  // 长期记忆写入（本地动作，跨对话保留）
  'remember': _VerbSpec(1000, 1000, {}),
  'ddz': _VerbSpec(8000, 15000, {'ttl'}),
  // 本地回放已保存的技能宏（参数格式同 ddz：技能名 或 技能名|key=value），无需逐步模型决策
  'skill': _VerbSpec(30000, 120000, {'ttl'}),
};

/// wait 最长可等待毫秒数（模型常输出 wait 1500 / wait 2000 等按秒计的值，放宽到 5 秒，
/// 超过上限才报 E01；等待本身是本地动作，不占屏幕 TTL 预算）。
const int maxWaitMs = 5000;

const List<String> keyNames = [
  'BACK',
  'HOME',
  'ENTER',
  'DEL',
  'RECENT',
  'TAB',
];

const List<String> scrollDirs = ['up', 'down', 'left', 'right'];
const List<String> thenKeys = ['ENTER', 'BACK', 'TAB'];

/// 一条 DSL 动作
class DslAction {
  final String verb;
  final Selector? selector; // tap / press / scroll
  final String? text; // type / open / ask / done
  final String? keyName; // key
  final int? waitMs; // wait
  final int? fromX, fromY, toX, toY; // swipe
  final String? toolName; // call：本地工具名（如 netpen_status）
  final String? toolArgs; // call：参数 JSON 字符串（默认 {}）

  // modifiers
  final int? ttl;
  final int? dur;
  final int? at;
  final int? retry;
  final int? step;
  final String? hash;
  final String? expect;
  final String? dir;
  final String? then;

  /// shot / screenshot 的裁剪区域（屏幕像素）：[x1, y1, x2, y2]，左上右下
  final List<int>? rect;

  const DslAction({
    required this.verb,
    this.selector,
    this.text,
    this.keyName,
    this.waitMs,
    this.fromX,
    this.fromY,
    this.toX,
    this.toY,
    this.toolName,
    this.toolArgs,
    this.ttl,
    this.dur,
    this.at,
    this.retry,
    this.step,
    this.hash,
    this.expect,
    this.dir,
    this.then,
    this.rect,
  });

  /// 规范里 ttl 的缺省值（普通 UI 动作 700ms 等，见 5.1 表）
  int get effectiveTtl => ttl ?? _verbSpecs[verb]!.defaultTtl;
  int get maxTtl => _verbSpecs[verb]!.maxTtl;

  Map<String, dynamic> toJson() => {
        'verb': verb,
        if (selector != null) 'selector': selector!.toJson(),
        if (text != null) 'text': text,
        if (keyName != null) 'key': keyName,
        if (waitMs != null) 'wait': waitMs,
        if (fromX != null) 'from': [fromX, fromY],
        if (toX != null) 'to': [toX, toY],
        if (toolName != null) 'tool': toolName,
        if (toolArgs != null) 'args': toolArgs,
        if (ttl != null) 'ttl': ttl,
        if (dur != null) 'dur': dur,
        if (at != null) 'at': at,
        if (retry != null) 'retry': retry,
        if (step != null) 'step': step,
        if (hash != null) 'hash': hash,
        if (expect != null) 'expect': expect,
        if (dir != null) 'dir': dir,
        if (then != null) 'then': then,
        if (rect != null) 'rect': rect,
      };
}

/// 一个动作批次
class DslBatch {
  /// 原始 DSL 文本（digest 基于它的 UTF-8 字节）
  final String raw;
  final List<DslAction> actions;

  const DslBatch(this.raw, this.actions);

  /// 形如 `sha256:ab12...`
  String get digest => 'sha256:${crypto.sha256.convert(utf8.encode(raw))}';
}

/// 批次解析入口
class DslParser {
  final String src;
  int i = 0;

  DslParser(this.src);

  /// 解析完整批次。任何语法/语义错误都抛 [DslError]（E01）。
  static DslBatch parse(String src) {
    final bytes = utf8.encode(src).length;
    if (bytes > kMaxBatchBytes) {
      throw DslError('E01', '批次 $bytes 字节，超过 $kMaxBatchBytes 字节上限，请拆批');
    }
    final p = DslParser(src);
    p._skipWs();
    if (p.i >= src.length) throw DslError('E01', '空批次', 0);
    final actions = <DslAction>[];
    const modKeys = <String>{
      'ttl',
      'dur',
      'at',
      'hash',
      'expect',
      'retry',
      'step',
      'dir',
      'then',
      'rect',
    };
    while (true) {
      p._skipWs();
      final save = p.i;
      final peekId = p._peekIdentOrNull();
      var handledTailMod = false;
      if (peekId != null && modKeys.contains(peekId) && actions.isNotEmpty) {
        p.i = save + peekId.length;
        p._skipWs();
        if (p.i < src.length && src[p.i] == '=') {
          // 兼容模型把 ttl 等修饰符单独写成一段：... ; ttl=2000 ; shot
          // 将这段修饰符合并到前一个动作上，而不是当成「未知动词 ttl」。
          p.i = save;
          final prev = actions.removeLast();
          final sp = _verbSpecs[prev.verb]!;
          actions.add(
              p._parseModifierList(prev, prev.verb, sp.modifiers, sp.maxTtl));
          handledTailMod = true;
        } else {
          p.i = save;
        }
      }
      if (!handledTailMod) {
        p.i = save;
        actions.add(p._parseAction());
      }
      if (actions.length > kMaxActionsPerBatch) {
        throw DslError('E01', '单批次动作数超过 $kMaxActionsPerBatch 条，请拆批');
      }
      p._skipWs();
      if (p.i >= src.length) break;
      if (src[p.i] == ';') {
        p.i++;
        while (p.i < src.length &&
            (src[p.i] == ' ' ||
                src[p.i] == '\t' ||
                src[p.i] == '\n' ||
                src[p.i] == '\r')) {
          p.i++;
        }
        if (p.i >= src.length) {
          throw DslError('E01', '批次不能以 ; 结尾', p.i - 1);
        }
        continue;
      }
      if (src[p.i] == '\n' || src[p.i] == '\r') {
        while (p.i < src.length &&
            (src[p.i] == ' ' ||
                src[p.i] == '\t' ||
                src[p.i] == '\n' ||
                src[p.i] == '\r')) {
          p.i++;
        }
        if (p.i >= src.length) break;
        continue;
      }
      throw DslError('E01', '动作之间需要用 ; 或换行分隔（发现「${src[p.i]}」）', p.i);
    }
    return DslBatch(src, actions);
  }

  // ---------- 基础读取 ----------

  bool _skipWs() {
    final start = i;
    while (i < src.length && (src[i] == ' ' || src[i] == '\t')) {
      i++;
    }
    return i > start;
  }

  String? _peekIdentOrNull() {
    if (i >= src.length || !_isLetter(src.codeUnitAt(i))) return null;
    var j = i + 1;
    while (j < src.length && _isIdentChar(src.codeUnitAt(j))) {
      j++;
    }
    return src.substring(i, j);
  }

  String _readIdent(String what) {
    final start = i;
    if (i < src.length && _isLetter(src.codeUnitAt(i))) {
      i++;
      while (i < src.length && _isIdentChar(src.codeUnitAt(i))) {
        i++;
      }
      return src.substring(start, i);
    }
    throw DslError('E01', '这里需要$what', i);
  }

  static bool _isLetter(int c) =>
      (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A);

  static bool _isDigit(int c) => c >= 0x30 && c <= 0x39;

  static bool _isIdentChar(int c) =>
      _isLetter(c) || _isDigit(c) || c == 0x5F || c == 0x2D;

  int _readInt(String what) {
    final start = i;
    if (i < src.length && src[i] == '-') i++; // 负数在范围校验里会报错
    while (i < src.length && _isDigit(src.codeUnitAt(i))) {
      i++;
    }
    if (i == start || (i == start + 1 && src[start] == '-')) {
      throw DslError('E01', '$what 需要一个整数', start);
    }
    return int.parse(src.substring(start, i));
  }

  String _readString() {
    if (i >= src.length || src[i] != '"') {
      throw DslError('E01', '这里需要一个双引号字符串', i);
    }
    i++;
    final sb = StringBuffer();
    while (true) {
      if (i >= src.length) {
        throw DslError('E01', '字符串没有闭合（缺少结尾的 "）', i);
      }
      final c = src[i];
      if (c == '"') {
        i++;
        break;
      }
      if (c == '\\') {
        i++;
        if (i >= src.length) {
          throw DslError('E01', '转义符没有后续字符', i);
        }
        final e = src[i];
        i++;
        switch (e) {
          case '"':
            sb.write('"');
            break;
          case '\\':
            sb.write('\\');
            break;
          case 'n':
            sb.write('\n');
            break;
          case 't':
            sb.write('\t');
            break;
          default:
            throw DslError('E01', '不支持的转义 \\$e（只允许 \\" \\\\ \\n \\t）', i - 1);
        }
      } else {
        sb.write(c);
        i++;
      }
    }
    final s = sb.toString();
    final bytes = utf8.encode(s).length;
    if (bytes > kMaxStringBytes) {
      throw DslError('E01', '字符串 $bytes 字节，超过 $kMaxStringBytes 字节上限');
    }
    return s;
  }

  /// 解析 rect=(x1,y1,x2,y2)：屏幕像素，左上右下，要求 0≤x1<x2、0≤y1<y2
  List<int> _parseRect() {
    final start = i;
    if (i >= src.length || src[i] != '(') {
      throw DslError('E01', 'rect 写法为 (x1,y1,x2,y2)', i);
    }
    i++;
    final v = <int>[];
    for (var k = 0; k < 4; k++) {
      _skipWs();
      v.add(_readInt('rect 坐标'));
      _skipWs();
      if (k < 3) {
        if (i >= src.length || src[i] != ',') {
          throw DslError('E01', 'rect 应写成 (x1,y1,x2,y2)', i);
        }
        i++;
      }
    }
    if (i >= src.length || src[i] != ')') {
      throw DslError('E01', 'rect 缺少右括号 )', i);
    }
    i++;
    final maxSide = 4000;
    if (v[0] < 0 || v[1] < 0) {
      throw DslError('E01', 'rect 坐标不能为负', start);
    }
    if (v[2] <= v[0] || v[3] <= v[1]) {
      throw DslError('E01', 'rect 需要 x2>x1 且 y2>y1（左上右下）', start);
    }
    if (v[2] > maxSide || v[3] > maxSide) {
      throw DslError('E01', 'rect 超出屏幕范围（最大 $maxSide）', start);
    }
    return v;
  }

  (int, int) _parseCoord() {
    if (i >= src.length || src[i] != '(') {
      throw DslError('E01', '这里需要坐标，例如 (180,230)', i);
    }
    i++;
    _skipWs();
    final x = _readInt('坐标 x');
    _skipWs();
    if (i >= src.length || src[i] != ',') {
      throw DslError('E01', '坐标应写成 (x,y)', i);
    }
    i++;
    _skipWs();
    final y = _readInt('坐标 y');
    _skipWs();
    if (i >= src.length || src[i] != ')') {
      throw DslError('E01', '坐标缺少右括号 )', i);
    }
    i++;
    return (x, y);
  }

  // ---------- 语法 ----------

  DslAction _parseAction() {
    final verbStart = i;
    final verb = _readIdent('动作动词');
    final spec = _verbSpecs[verb];
    if (spec == null) {
      throw DslError(
          'E01', '未知动词「$verb」（只允许 ${_verbSpecs.keys.join(' / ')}）', verbStart);
    }
    final action = _parseValue(verb);
    return _parseModifierList(action, verb, spec.modifiers, spec.maxTtl);
  }

  DslAction _parseModifierList(
      DslAction action, String verb, Set<String> allowedMods, int maxTtl) {
    final seen = <String>{};
    var ttl = action.ttl;
    var dur = action.dur;
    var at = action.at;
    var retry = action.retry;
    var step = action.step;
    var hashV = action.hash;
    var expectV = action.expect;
    var dirV = action.dir;
    var thenV = action.then;
    var rectV = action.rect;

    while (true) {
      _skipWs();
      if (i >= src.length ||
          src[i] == ';' ||
          src[i] == '\n' ||
          src[i] == '\r') {
        break;
      }
      final mStart = i;
      final name = _readIdent('修饰符');
      if (i >= src.length || src[i] != '=') {
        throw DslError('E01', '修饰符 $name 后面需要 =', i);
      }
      i++;
      if (!allowedMods.contains(name)) {
        final allowed = allowedMods.isEmpty ? '无' : allowedMods.join(' / ');
        throw DslError('E01', '动词 $verb 不支持修饰符 $name（可用：$allowed）', mStart);
      }
      if (!seen.add(name)) {
        throw DslError('E01', '修饰符 $name 重复出现', mStart);
      }
      switch (name) {
        case 'ttl':
          ttl = _readInt('ttl');
          if (ttl < 1) throw DslError('E01', 'ttl 必须大于 0', mStart);
          if (ttl > maxTtl) ttl = maxTtl; // 超过建议上限时收敛到上限
          break;
        case 'dur':
          dur = _readInt('dur');
          if (dur < 30 || dur > 5000) {
            throw DslError('E01', 'dur 范围应为 30~5000 ms', mStart);
          }
          break;
        case 'at':
          at = _readInt('at');
          if (at < 0) throw DslError('E01', 'at 不能为负', mStart);
          break;
        case 'retry':
          retry = _readInt('retry');
          if (retry < 0) throw DslError('E01', 'retry 不能为负', mStart);
          if (retry > 3) retry = 3;
          break;
        case 'step':
          step = _readInt('step');
          if (step < 20 || step > 2000) {
            throw DslError('E01', 'step 范围应为 20~2000', mStart);
          }
          break;
        case 'hash':
          hashV = _readString();
          if (hashV.isEmpty) throw DslError('E01', 'hash 不能为空', mStart);
          break;
        case 'expect':
          expectV = _readString();
          break;
        case 'dir':
          dirV = _readIdent('方向（up / down / left / right）');
          if (!scrollDirs.contains(dirV)) {
            throw DslError('E01', 'dir 只能是 ${scrollDirs.join(' / ')}', mStart);
          }
          break;
        case 'then':
          thenV = _readIdent('按键（ENTER / BACK / TAB）');
          if (!thenKeys.contains(thenV)) {
            throw DslError('E01', 'then 只能是 ${thenKeys.join(' / ')}', mStart);
          }
          break;
        case 'rect':
          rectV = _parseRect();
          break;
      }
    }

    return DslAction(
      verb: action.verb,
      selector: action.selector,
      text: action.text,
      keyName: action.keyName,
      waitMs: action.waitMs,
      fromX: action.fromX,
      fromY: action.fromY,
      toX: action.toX,
      toY: action.toY,
      toolName: action.toolName,
      toolArgs: action.toolArgs,
      ttl: ttl,
      dur: dur,
      at: at,
      retry: retry,
      step: step,
      hash: hashV,
      expect: expectV,
      dir: dirV,
      then: thenV,
      rect: rectV,
    );
  }

  /// 解析动词后的第一个参数 [verb]（EBNF: action = verb, ws, selector_or_value, { ws, modifier }）
  DslAction _parseValue(String verb) {
    if (verb == 'noop') {
      // noop 没有参数；后面只能是 ; 或结束（有修饰符会落入 modifier 循环并按不支持报错）
      return const DslAction(verb: 'noop');
    }
    if (verb == 'shot' || verb == 'screenshot') {
      // 截图动词没有参数（可跟 ttl 修饰符）：shot  /  shot ttl=2000
      return DslAction(verb: verb);
    }
    final hadWs = _skipWs();
    if (!hadWs) {
      throw DslError('E01', '动词 $verb 后面需要空格', i);
    }
    switch (verb) {
      case 'tap':
      case 'press':
      case 'scroll':
        return DslAction(verb: verb, selector: _parseSelector());
      case 'swipe':
        final a = _parseCoord();
        _skipWs();
        if (i + 1 >= src.length || src[i] != '-' || src[i + 1] != '>') {
          throw DslError('E01', 'swipe 写法为 (x1,y1) -> (x2,y2)', i);
        }
        i += 2;
        _skipWs();
        final b = _parseCoord();
        return DslAction(
            verb: verb, fromX: a.$1, fromY: a.$2, toX: b.$1, toY: b.$2);
      case 'type':
      case 'open':
      case 'ask':
      case 'done':
        final s = _readString();
        if ((verb == 'open' || verb == 'ask' || verb == 'done') && s.isEmpty) {
          throw DslError('E01', '$verb 的文本不能为空', i);
        }
        return DslAction(verb: verb, text: s);
      case 'remember':
        // 兼容带双引号 remember "内容" 和不带引号 remember 内容（到 ; 或行尾）
        String s;
        if (src[i] == '"') {
          s = _readString();
        } else {
          final start = i;
          while (i < src.length && src[i] != ';' && src[i] != '\n') {
            i++;
          }
          s = src.substring(start, i).trim();
        }
        if (s.isEmpty) {
          throw DslError('E01', 'remember 的记忆文本不能为空', i);
        }
        return DslAction(verb: verb, text: s);
      case 'ddz':
        final s = _readString();
        if (s.isEmpty) {
          throw DslError('E01', 'ddz 的参数字符串不能为空（写在英文双引号里）', i);
        }
        return DslAction(verb: verb, text: s);
      case 'skill':
        String s;
        if (src[i] == '"') {
          s = _readString();
        } else {
          final start = i;
          while (i < src.length && src[i] != ';' && src[i] != '\n') {
            i++;
          }
          s = src.substring(start, i).trim();
        }
        s = s.trim();
        if (s.isEmpty) {
          throw DslError('E01', 'skill 需要技能名（例如 skill "open-app-shot|app=com.android.settings"）', i);
        }
        return DslAction(verb: verb, text: s);
      case 'key':
        final kStart = i;
        final k = _readIdent('按键名').toUpperCase();
        if (!keyNames.contains(k)) {
          throw DslError('E01', '未知按键「$k」（可用：${keyNames.join(' / ')}）', kStart);
        }
        return DslAction(verb: verb, keyName: k);
      case 'wait':
        final ms = _readInt('毫秒数');
        if (ms < 0 || ms > maxWaitMs) {
          throw DslError('E01', 'wait 范围 0~$maxWaitMs ms', i);
        }
        return DslAction(verb: verb, waitMs: ms);
      case 'call':
        // call <工具名> ["参数JSON"]：工具名后可选一个双引号字符串（JSON 参数），省略即 {}；
        // 参数里不能有未转义的双引号，所以 JSON 要写成 "{\"domain\":\"*.openai.com\"}"
        final tStart = i;
        final tool = _readIdent('工具名');
        if (tool.isEmpty) throw DslError('E01', 'call 需要工具名', tStart);
        _skipWs();
        var argText = '{}';
        if (i < src.length && src[i] == '"') {
          argText = _readString();
          if (argText.trim().isEmpty) argText = '{}';
        }
        return DslAction(
            verb: verb, text: tool, toolName: tool, toolArgs: argText);
    }
    throw DslError('E01', '未知动词「$verb」', i);
  }

  Selector _parseSelector() {
    if (i >= src.length) {
      throw DslError(
          'E01', '缺少选择器（@节点 / #"resource-id" / "文本" / ~"正则" / (x,y)）', i);
    }
    final c = src[i];
    if (c == '@') {
      i++;
      final id = _readIdent('节点引用（例如 @n12）');
      return Selector.node(id);
    }
    if (c == '#') {
      i++;
      if (i >= src.length || src[i] != '"') {
        throw DslError('E01', 'resource 选择器写法为 #"resource-id"（DSL 不支持注释）', i);
      }
      final s = _readString();
      if (s.isEmpty) throw DslError('E01', 'resource-id 不能为空', i);
      return Selector.resource(s);
    }
    if (c == '~') {
      i++;
      final s = _readString();
      if (s.isEmpty) throw DslError('E01', '正则不能为空', i);
      if (s.length > kMaxRegexLength) {
        throw DslError('E01', '正则长度超过 $kMaxRegexLength 个字符', i);
      }
      try {
        RegExp(s);
      } catch (_) {
        throw DslError('E01', '正则语法错误：$s', i);
      }
      return Selector.regex(s);
    }
    if (c == '"') {
      final s = _readString();
      if (s.isEmpty) throw DslError('E01', '文本选择器不能为空', i);
      return Selector.exactText(s);
    }
    if (c == '(') {
      final p = _parseCoord();
      return Selector.coords(p.$1, p.$2);
    }
    throw DslError('E01', '无法识别的选择器「$c」', i);
  }
}

/// 流式片段缓冲（规范 4.1 / 4.3）：
/// 阶段 A：`feed` 只做增量预解析，不产生任何动作；
/// 阶段 B：`commit` 校验 last=true 与 digest 后返回完整批次。
class DslStreamBuffer {
  final String id;
  String _buffer = '';
  bool lastSeen = false;
  bool committed = false;

  /// 最近一次预解析是否已能完整解析（不代表可以执行）
  DslBatch? preview;
  DslError? previewError;

  DslStreamBuffer(this.id);

  String get raw => _buffer;

  /// 喂入一个 frag 片段。返回当前是否可以完整预解析（仅预览信息）。
  bool feed(String part, {bool last = false}) {
    if (committed) {
      throw DslError('E01', '批次 $id 已提交，不能再追加片段');
    }
    _buffer += part;
    if (last) lastSeen = true;
    try {
      preview = DslParser.parse(_buffer);
      previewError = null;
      return true;
    } on DslError catch (e) {
      preview = null;
      previewError = e;
      return false;
    }
  }

  /// 提交批次：确认片段完整（last=true）并校验 digest。
  DslBatch commit(String digest) {
    if (committed) {
      throw DslError('E01', '批次 $id 已提交，不能重复提交');
    }
    if (!lastSeen) {
      throw DslError('E01', '片段尚未接收完整（缺少 last=true），拒绝提交');
    }
    final batch = DslParser.parse(_buffer);
    if (digest != batch.digest) {
      throw DslError('E10', 'digest 不匹配，拒绝提交');
    }
    committed = true;
    return batch;
  }
}

/// 把模型吐出的各种野生 DSML / XML 工具调用文本转成合法 Skydive DSL 批次。
/// 兼容：<|DSML|invoke>、< | | DSML | | invoke>（管道符带空格）、name="tap (x,y)"（参数写在 name 里）、
/// 裸文本参数 body（无 parameter 标签）、phone_* 工具名别名、以及 ddz 参数重组。
String? tryConvertDsmlScript(String raw) {
  if (!raw.contains('DSML') || !raw.contains('invoke')) return null;
  var t = raw.replaceAll('｜', '|');
  // 先归一化闭合标签头（</...DSML|... → </dsml_），再归一化开放标签头
  t = t.replaceAll(RegExp(r'<\s*/\s*(?:\|\s*)+DSML(?:\s*\|)*\s*'), '</dsml_');
  t = t.replaceAll(RegExp(r'<\s*(?:\|\s*)+DSML(?:\s*\|)*\s*'), '<dsml_');
  t = t.replaceAll('</dsml_calls>', '').replaceAll('<dsml_calls>', '');
  final invRe = RegExp(
      r'<dsml_invoke([^>\n]*)(?:>|$)([\s\S]*?)(?:</dsml_invoke>|(?=<dsml_invoke)|$)',
      caseSensitive: false);
  final paramRe = RegExp(
      r'<dsml_parameter([^>]*)>([\s\S]*?)(?:</dsml_parameter>|(?=<dsml_)|$)',
      caseSensitive: false);
  final lines = <String>[];
  final knownVerbs = {
    'tap',
    'press',
    'swipe',
    'type',
    'key',
    'scroll',
    'open',
    'wait',
    'ask',
    'done',
    'noop',
    'call',
    'shot',
    'remember',
    'ddz',
    'skill',
  };

  String cleanVal(String s) {
    var v = s.replaceAll(RegExp(r'<[^>]+>'), '').trim();
    // 去掉参数尾部残留的闭合标签碎片
    final cut = v.indexOf('</');
    if (cut >= 0) v = v.substring(0, cut).trim();
    return v.replaceAll('"', "'");
  }

  for (final m in invRe.allMatches(t)) {
    final attrsStr = m.group(1) ?? '';
    final body = m.group(2) ?? '';
    var rawName = '';
    final nmQuoted =
        RegExp(r'''name\s*=\s*["']([^"']*)["']''').firstMatch(attrsStr);
    final nmBare = RegExp(r'name\s*=\s*([^\s>]+)').firstMatch(attrsStr);
    if (nmQuoted != null) {
      rawName = (nmQuoted.group(1) ?? '').trim();
    } else if (nmBare != null) {
      rawName = (nmBare.group(1) ?? '').trim();
    }
    var name = rawName.toLowerCase();
    var inlineArg = '';
    final sp = rawName.indexOf(RegExp(r'\s'));
    if (sp > 0) {
      name = rawName.substring(0, sp).toLowerCase();
      inlineArg = rawName.substring(sp).trim();
    }

    final pairs = <(String, String)>[];
    for (final pm in paramRe.allMatches(body)) {
      final pa = pm.group(1) ?? '';
      final pnameMatch =
          RegExp(r'''name\s*=\s*["']?([^"'\s>]+)''').firstMatch(pa);
      final key = (pnameMatch?.group(1) ?? '').toLowerCase().trim();
      final val = cleanVal(pm.group(2) ?? '');
      if (key.isNotEmpty && val.isNotEmpty) pairs.add((key, val));
    }
    // 裸文本参数：把 parameter 块从 body 里挖掉后剩下的文字
    final rawBody = cleanVal(body.replaceAll(
        RegExp(r'<dsml_parameter[\s\S]*?(?:</dsml_parameter>|(?=<dsml_))'),
        ''));
    final orderedVals = pairs.map((e) => e.$2).toList();
    final rawArg = orderedVals.isNotEmpty
        ? orderedVals.first
        : (inlineArg.isNotEmpty ? inlineArg : rawBody);

    String pick(List<String> keys) {
      for (final k in keys) {
        for (final e in pairs) {
          if (e.$1 == k || e.$1.contains(k)) return e.$2;
        }
      }
      return '';
    }

    String numStr(String s, String fallback) {
      final d = double.tryParse(s.trim());
      return d != null ? d.round().toString() : fallback;
    }

    // 从一段文本里提取 (x,y) 坐标
    (int, int)? xyFrom(String s) {
      final mm = RegExp(r'(-?\d{1,4})\s*[,，]\s*(-?\d{1,4})').firstMatch(s);
      if (mm == null) return null;
      return (int.parse(mm.group(1)!), int.parse(mm.group(2)!));
    }

    switch (name) {
      case 'phone_open_app':
      case 'open_app':
      case 'launch_app':
      case 'open':
        final named = pick(['package', 'pkg', 'app', 'name']);
        var pkg = named.isNotEmpty ? named : rawArg;
        if (pkg.isEmpty) pkg = inlineArg;
        final pkgMatch = RegExp(r'[a-zA-Z][a-zA-Z0-9_]*(?:\.[a-zA-Z0-9_]+)+')
            .firstMatch(pkg);
        if (pkgMatch != null) {
          pkg = pkgMatch.group(0)!;
        } else {
          pkg = pkg.split(RegExp(r'\s+')).first.trim();
        }
        if (pkg.isNotEmpty) lines.add('open "${cleanVal(pkg)}"');
        break;
      case 'phone_tap':
      case 'tap':
        final x = pick(['x']);
        final y = pick(['y']);
        final text = pick(['text', 'label', 'content']);
        final xy = (x.isNotEmpty && y.isNotEmpty)
            ? xyFrom('$x,$y')
            : xyFrom(rawArg.isNotEmpty ? rawArg : inlineArg);
        if (xy != null) {
          lines.add('tap (${xy.$1},${xy.$2})');
        } else if (text.isNotEmpty) {
          lines.add('tap "${cleanVal(text)}"');
        }
        break;
      case 'phone_tap_text':
      case 'tap_text':
        final text = pick(['text', 'label', 'content']);
        if (text.isNotEmpty) lines.add('tap "${cleanVal(text)}"');
        break;
      case 'press':
        final x = pick(['x']);
        final y = pick(['y']);
        final xy =
            (x.isNotEmpty && y.isNotEmpty) ? xyFrom('$x,$y') : xyFrom(rawArg);
        if (xy != null) lines.add('press (${xy.$1},${xy.$2}) dur=600');
        break;
      case 'swipe':
      case 'phone_swipe':
        final nums = RegExp(r'-?\d{1,4}')
            .allMatches(rawArg)
            .map((e) => e.group(0)!)
            .toList();
        final x1 = pick(['x1']);
        final y1 = pick(['y1']);
        final x2 = pick(['x2']);
        final y2 = pick(['y2']);
        if (x1.isNotEmpty && y1.isNotEmpty && x2.isNotEmpty && y2.isNotEmpty) {
          lines.add(
              'swipe (${numStr(x1, '0')},${numStr(y1, '0')}) -> (${numStr(x2, '0')},${numStr(y2, '0')}) dur=300');
        } else if (nums.length >= 4) {
          lines.add(
              'swipe (${nums[0]},${nums[1]}) -> (${nums[2]},${nums[3]}) dur=300');
        }
        break;
      case 'type':
      case 'input':
      case 'phone_input':
        final text = pick(['text', 'content', 'value']);
        final useText = text.isNotEmpty ? text : rawArg;
        if (useText.isNotEmpty) {
          lines.add('type "${cleanVal(useText)}"');
        }
        break;
      case 'phone_global':
        final act = (pick(['action', 'global_action', 'type']).isNotEmpty
                ? pick(['action', 'global_action', 'type'])
                : rawArg)
            .toUpperCase();
        if (act.contains('BACK')) {
          lines.add('key BACK');
        } else if (act.contains('HOME')) {
          lines.add('key HOME');
        } else if (act.contains('RECENT')) {
          lines.add('key RECENT');
        }
        break;
      case 'back':
        lines.add('key BACK');
        break;
      case 'key':
        var k = (pick(['key', 'key_name', 'action', 'code']).isNotEmpty
                ? pick(['key', 'key_name', 'action', 'code'])
                : (orderedVals.isNotEmpty ? orderedVals.first : rawArg))
            .toUpperCase()
            .trim();
        if (k.contains('BACK')) {
          k = 'BACK';
        } else if (k.contains('HOME')) {
          k = 'HOME';
        } else if (k.contains('ENTER') || k == 'OK') {
          k = 'ENTER';
        } else if (k.contains('DEL') || k.contains('BACKSPACE')) {
          k = 'DEL';
        } else if (k.contains('RECENT')) {
          k = 'RECENT';
        } else if (k.contains('TAB')) {
          k = 'TAB';
        }
        if (keyNames.contains(k)) lines.add('key $k');
        break;
      case 'wait':
        var ms = int.tryParse(rawArg) ?? 500;
        if (ms < 100) ms = 100;
        if (ms > 10000) ms = 10000;
        lines.add('wait $ms');
        break;
      case 'shot':
      case 'screenshot':
      case 'phone_screen':
      case 'see':
        lines.add('shot');
        break;
      case 'remember':
      case 'memory_save':
        final text = pick(['content', 'text', 'memory']);
        final useText = text.isNotEmpty ? text : rawArg;
        if (useText.isNotEmpty) {
          lines.add('remember "${cleanVal(useText)}"');
        }
        break;
      case 'doudizhu_hint':
      case 'ddz':
        final direct = pick(['spec', 'args', 'params', 'query']);
        var spec = direct.isNotEmpty ? direct : '';
        if (spec.isEmpty) {
          final keys = [
            'mode',
            'hand',
            'last',
            'role',
            'lz',
            'mate',
            'last_from',
            'opp',
            'fx',
            'lx',
            'cy',
            'play',
            'pass',
            'exec',
            'btn'
          ];
          final parts = <String>[];
          for (final k in keys) {
            final v = pick([k]);
            if (v.isNotEmpty)
              parts.add('$k=${cleanVal(v).replaceAll('|', ' ')}');
          }
          if (parts.isNotEmpty) spec = parts.join('|');
        }
        if (spec.isEmpty) {
          spec = cleanVal(inlineArg.isNotEmpty ? inlineArg : rawBody);
        }
        spec = spec.replaceAll(RegExp(r'\s*=\s*'), '=').trim();
        if (spec.isNotEmpty) {
          lines.add('ddz "${spec.replaceAll('"', "'")}"');
        }
        break;
      case 'done':
        final namedMsg = pick(['message', 'text', 'result', 'content']);
        var msg = namedMsg.isNotEmpty ? namedMsg : rawArg;
        if (msg.isEmpty) msg = '已完成';
        lines.add('done "${cleanVal(msg)}"');
        break;
      case 'noop':
        lines.add('noop');
        break;
      default:
        // 标准 DSL 动词直接带参数的场景（如 invoke name="wait">1000）
        if (knownVerbs.contains(name)) {
          if (name == 'shot' || name == 'noop') {
            lines.add(name);
          } else if (rawArg.isNotEmpty) {
            final cleanArg = cleanVal(rawArg);
            if (name == 'open' ||
                name == 'done' ||
                name == 'remember' ||
                name == 'ask' ||
                name == 'type' ||
                name == 'skill' ||
                name == 'ddz') {
              lines.add('$name "$cleanArg"');
            } else {
              lines.add('$name $cleanArg');
            }
          }
        } else if (RegExp(r'^[a-z][a-z0-9_]*$').hasMatch(name)) {
          // 非屏幕类普通 function 工具（如 ask_workbuddy、get_current_time）：
          // 转成 DSL 的 call 动词透传给 runTool，避免模型用 DSML 调用时静默丢失
          final argMap = <String, dynamic>{};
          for (final e in pairs) {
            argMap[e.$1] = e.$2;
          }
          if (argMap.isEmpty && rawArg.isNotEmpty) {
            argMap[name == 'ask_workbuddy' ? 'question' : 'input'] =
                cleanVal(rawArg);
          }
          final jsonStr = jsonEncode(argMap);
          final esc =
              jsonStr.replaceAll('\\', '\\\\').replaceAll('"', '\\"');
          lines.add('call $name "$esc" ttl=60000');
        }
        break;
    }
  }
  return lines.isEmpty ? null : lines.join(' ; ');
}

/// 仅用于聊天界面展示：若本条助手消息是 `done "..."` 收尾指令，提取引号内的最终答复文本；
/// 不修改会话里存给模型的原始 DSL 内容。非 done 消息返回 null。
String? skydiveDoneAnswerText(String raw) {
  var t = raw.trim();
  if (t.startsWith('```') && t.endsWith('```') && t.length >= 6) {
    t = t.substring(3, t.length - 3).trim();
    if (t.startsWith('dsl')) t = t.substring(3).trim();
  }
  if (!t.startsWith('done')) return null;
  // 第 5 个字符必须是空白或引号，避免误伤 done_xxx 等词
  if (t.length > 4 && t[4] != ' ' && t[4] != '\t' && t[4] != '\n' && t[4] != '"') {
    return null;
  }
  var rest = t.length > 4 ? t.substring(4).trim() : '';
  if (rest.length >= 2 && rest.startsWith('"') && rest.endsWith('"')) {
    rest = rest.substring(1, rest.length - 1);
    rest = rest
        .replaceAll('\\"', '"')
        .replaceAll('\\n', '\n')
        .replaceAll('\\\\', '\\');
  }
  return rest.isEmpty ? '已完成' : rest;
}

/// 仅用于聊天界面展示：把 `〔Skydive 回执〕...` 压缩成一行可读摘要（如 `✓ ask_workbuddy · E00 · 20.3s`）。
String skydiveReceiptSummary(String content) {
  var body = content.trim();
  if (body.startsWith('〔Skydive 回执〕')) {
    body = body.substring('〔Skydive 回执〕'.length).trim();
  }
  String clip(String s, [int n = 40]) =>
      s.length > n ? '${s.substring(0, n)}…' : s;
  try {
    if (body.startsWith('{')) {
      final m = jsonDecode(body);
      if (m is Map) {
        if (m['done'] == true) {
          final msg = (m['message'] ?? '').toString().trim();
          return msg.isEmpty ? '任务已完成' : '任务已完成 · ${clip(msg)}';
        }
        final acks = m['acks'];
        if (acks is List && acks.isNotEmpty) {
          final first = acks.first;
          if (first is Map) {
            final code = (first['code'] ?? 'E00').toString();
            final detail = first['detail'];
            var tool = '';
            if (detail is Map) {
              tool = (detail['tool'] ?? detail['action'] ?? '').toString();
            }
            if (tool.isEmpty) tool = (first['action'] ?? first['verb'] ?? '').toString();
            final ms = (first['ms'] is num) ? (first['ms'] as num).toDouble() : 0.0;
            final dur = ms >= 1000 ? '${(ms / 1000).toStringAsFixed(1)}s' : '${ms.round()}ms';
            final parts = <String>[
              if (tool.isNotEmpty) tool,
              code,
              dur,
              if (acks.length > 1) '等 ${acks.length} 项',
            ];
            return parts.join(' · ');
          }
        }
        if (m['error'] != null) return '执行异常 · ${clip(m['error'].toString())}';
      }
    }
  } catch (_) {
    // 非 JSON 回执直接截取首行展示
  }
  final firstLine = body.split('\n').first.trim();
  return clip(firstLine.isEmpty ? '查看回执详情' : firstLine, 60);
}
