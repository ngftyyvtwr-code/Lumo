import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;

/// UI 快照（规范 2.4 / 5.2）：把无障碍 dump 的节点树整理成带 id / hash 的快照。
///
/// 节点 id 为 `n<dump index>`（如 @n12），只在本快照的 seq/hash 范围内有效；
/// 刷新快照后 seq+1、重新计算 hash，旧引用作废。
class UiNode {
  final String id; // 如 n12（DSL 里写 @n12）
  final String text;
  final String desc;
  final String cls;
  final String rid;
  final int left, top, right, bottom;
  final bool clickable;
  final bool editable;
  final bool scrollable;
  final bool enabled;

  const UiNode({
    required this.id,
    required this.text,
    required this.desc,
    required this.cls,
    required this.rid,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
    required this.clickable,
    required this.editable,
    required this.scrollable,
    required this.enabled,
  });

  int get cx => (left + right) ~/ 2;
  int get cy => (top + bottom) ~/ 2;

  /// 用来做安全判断 / 文本匹配的拼接串
  String get searchText =>
      [text, desc, rid].where((e) => e.isNotEmpty).join(' ');

  /// 给模型看的紧凑描述：@n12 Button "文本" rid=xx (l,t,r,b) clk edt
  String get promptLine {
    final b = StringBuffer('@$id');
    if (cls.isNotEmpty) b.write(' [$cls]');
    final label = text.isNotEmpty ? text : desc;
    if (label.isNotEmpty) b.write(' "$label"');
    if (desc.isNotEmpty && text.isNotEmpty && desc != text) b.write(' desc="$desc"');
    if (rid.isNotEmpty) b.write(' rid=$rid');
    b.write(' ($left,$top,$right,$bottom)');
    if (clickable) b.write(' clk');
    if (editable) b.write(' edt');
    if (scrollable) b.write(' scr');
    if (!enabled) b.write(' dis');
    return b.toString();
  }
}

class UiSnapshot {
  final int seq;
  final String hash;
  final String pkg;
  final int width;
  final int height;
  final List<UiNode> nodes;
  final bool truncated;

  const UiSnapshot({
    required this.seq,
    required this.hash,
    required this.pkg,
    required this.width,
    required this.height,
    required this.nodes,
    required this.truncated,
  });

  /// 从无障碍 dump 的 JSON 构建快照（[seq] 由调用方递增分配）。
  factory UiSnapshot.fromDump(Map<String, dynamic> dump, int seq) {
    final pkg = (dump['package'] ?? '').toString();
    final w = (dump['w'] is num) ? (dump['w'] as num).toInt() : 0;
    final h = (dump['h'] is num) ? (dump['h'] as num).toInt() : 0;
    final nodes = <UiNode>[];
    final rawNodes = (dump['nodes'] ?? const []) as List;
    for (final e in rawNodes) {
      if (e is! Map) continue;
      final m = Map<String, dynamic>.from(e);
      final idx = (m['i'] is num) ? (m['i'] as num).toInt() : nodes.length;
      final bounds = (m['bounds'] is List) ? (m['bounds'] as List) : const [];
      int bi(int k) => k < bounds.length && bounds[k] is num
          ? (bounds[k] as num).toInt()
          : 0;
      nodes.add(UiNode(
        id: 'n$idx',
        text: (m['text'] ?? '').toString(),
        desc: (m['desc'] ?? '').toString(),
        cls: (m['cls'] ?? '').toString(),
        rid: (m['rid'] ?? '').toString(),
        left: bi(0),
        top: bi(1),
        right: bi(2),
        bottom: bi(3),
        clickable: m['clickable'] == true,
        editable: m['editable'] == true,
        scrollable: m['scrollable'] == true,
        enabled: m['enabled'] != false,
      ));
    }
    final hash = computeHash(pkg, nodes);
    return UiSnapshot(
      seq: seq,
      hash: hash,
      pkg: pkg,
      width: w,
      height: h,
      nodes: nodes,
      truncated: dump['truncated'] == true,
    );
  }

  /// 页面结构哈希：取 sha256 前 8 位十六进制。只对结构关键字段做摘要，
  /// 页面内容变了 hash 就变，旧快照上的 @节点引用随之作废。
  static String computeHash(String pkg, List<UiNode> nodes) {
    final sb = StringBuffer(pkg);
    for (final n in nodes) {
      sb
        ..write('|')
        ..write(n.id)
        ..write(':')
        ..write(n.text)
        ..write(':')
        ..write(n.desc)
        ..write(':')
        ..write(n.cls)
        ..write(':')
        ..write(n.rid)
        ..write(':')
        ..write('${n.left},${n.top},${n.right},${n.bottom}')
        ..write(n.clickable ? ':1' : ':0')
        ..write(n.editable ? ':1' : ':0');
    }
    final hex = crypto.sha256.convert(utf8.encode(sb.toString())).toString();
    return hex.substring(0, 8);
  }

  UiNode? nodeById(String id) {
    for (final n in nodes) {
      if (n.id == id) return n;
    }
    return null;
  }

  /// resource-id 匹配：支持全名（com.x:id/btn）或短名（btn）
  bool matchesRid(UiNode n, String rid) {
    if (n.rid.isEmpty) return false;
    if (n.rid == rid) return true;
    final short = n.rid.contains('/') ? n.rid.substring(n.rid.lastIndexOf('/') + 1) : n.rid;
    return short == rid || n.rid.endsWith(':$rid');
  }

  /// 给模型看的快照文本
  String promptText({int maxNodes = 120}) {
    final sb = StringBuffer();
    sb.writeln('seq=$seq hash="$hash" pkg=$pkg screen=${width}x$height nodes=${nodes.length}');
    for (final n in nodes.take(maxNodes)) {
      sb.writeln(n.promptLine);
    }
    if (truncated || nodes.length > maxNodes) {
      sb.writeln('（节点已截断，只列出前 $maxNodes 个）');
    }
    return sb.toString();
  }
}