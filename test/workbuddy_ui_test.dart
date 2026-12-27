import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/workbuddy_ui.dart';

String dumpJson({
  String pkg = WorkBuddyUiClient.packageName,
  List<Map<String, dynamic>> nodes = const [],
}) =>
    jsonEncode({
      'ok': true,
      'package': pkg,
      'w': 1080,
      'h': 2400,
      'nodes': nodes,
    });

Map<String, dynamic> node(
  String label, {
  int l = 40,
  int t = 300,
  int r = 1040,
  int b = 380,
  String? cls,
  bool clickable = false,
  bool editable = false,
  bool descOnly = false,
}) {
  final m = <String, dynamic>{
    'cls': cls ?? (editable ? 'EditText' : 'TextView'),
    'clickable': clickable,
    'enabled': true,
    'center': [(l + r) ~/ 2, (t + b) ~/ 2],
    'bounds': [l, t, r, b],
  };
  if (editable) m['editable'] = true;
  if (descOnly) {
    m['desc'] = label;
  } else {
    m['text'] = label;
  }
  return m;
}

List<Map<String, dynamic>> homeNodes() => [
      node('语音输入', l: 84, t: 2082, r: 180, b: 2178, clickable: true, descOnly: true),
      node('', l: 192, t: 2082, r: 900, b: 2178, editable: true, clickable: true),
      node('添加附件', l: 900, t: 2082, r: 996, b: 2178, clickable: true, descOnly: true),
      node('任务', l: 0, t: 2250, r: 270, b: 2316),
      node('定时任务', l: 270, t: 2250, r: 540, b: 2316),
      node('领取每日积分', l: 700, t: 150, r: 1040, b: 230, clickable: true),
    ];

List<Map<String, dynamic>> inputStateNodes(String typed, {bool showSend = true}) => [
      node(typed, l: 96, t: 1265, r: 963, b: 1334, editable: true, clickable: true),
      node('快速', l: 204, t: 1403, r: 490, b: 1499, clickable: true, descOnly: true),
      node('语音输入', l: 84, t: 1403, r: 180, b: 1499, clickable: true, descOnly: true),
      node('添加附件', l: 780, t: 1403, r: 876, b: 1499, clickable: true, descOnly: true),
      if (showSend)
        node('发送消息', l: 900, t: 1397, r: 1008, b: 1505, clickable: true, descOnly: true),
    ];

void main() {
  group('WorkBuddy 纯函数节点识别', () {
    test('首页特征识别：识别语音输入/添加附件与底部输入框', () {
      final s = WbSnapshot.fromDumpString(dumpJson(nodes: homeNodes()));
      expect(s.ok, true);
      expect(WorkBuddyUiClient.isHomeScreen(s), true);
      expect(WorkBuddyUiClient.findInputBox(s)?.cy, 2130);

      final other = WbSnapshot.fromDumpString(dumpJson(pkg: 'com.qqgame.hlddz', nodes: homeNodes()));
      expect(WorkBuddyUiClient.isInPackage(other), false);
      expect(WorkBuddyUiClient.isHomeScreen(other), false);
    });

    test('弹窗关闭按钮：找小尺寸关闭图标，绝不点领取/充值/允许', () {
      final nodes = homeNodes()
        ..add(node('领取每日积分', l: 600, t: 600, r: 900, b: 680, clickable: true))
        ..add(node('关闭', l: 960, t: 500, r: 1030, b: 570, clickable: true, descOnly: true))
        ..add(node('去开启', l: 700, t: 800, r: 950, b: 880, clickable: true));
      final s = WbSnapshot.fromDumpString(dumpJson(nodes: nodes));
      final close = WorkBuddyUiClient.findPopupCloseButton(s);
      expect(close, isNotNull);
      expect(close!.cy, 535);
    });

    test('输入态输入框与「发送消息」按钮识别', () {
      final s = WbSnapshot.fromDumpString(dumpJson(nodes: inputStateNodes('你好')));
      final ib = WorkBuddyUiClient.findInputBox(s);
      expect(ib, isNotNull);
      expect(ib!.text, '你好');
      final sb = WorkBuddyUiClient.findSendButton(s);
      expect(sb, isNotNull);
      expect((sb!.cx, sb.cy), (954, 1451));
    });

    test('回复提取：排除 prompt 气泡、底部导航与工具按钮', () {
      final nodes = <Map<String, dynamic>>[
        ...inputStateNodes(''),
        node('Reply with exactly OK', l: 420, t: 420, r: 1020, b: 490, descOnly: false),
        node('OK', l: 48, t: 560, r: 260, b: 630, descOnly: true),
        node('复制', l: 48, t: 660, r: 160, b: 720, clickable: true),
        node('重新生成', l: 200, t: 660, r: 360, b: 720, clickable: true),
        node('分享', l: 400, t: 660, r: 520, b: 720, clickable: true),
      ];
      final s = WbSnapshot.fromDumpString(dumpJson(nodes: nodes));
      final reply = WorkBuddyUiClient.extractReplyFromNodes(s, 'Reply with exactly OK');
      expect(reply, 'OK');
      expect(WorkBuddyUiClient.findCopyButton(s)?.cy, 690);
      expect(WorkBuddyUiClient.hasCompletionActions(s, 'Reply with exactly OK'), true);
      expect(WorkBuddyUiClient.findCopyButton(s, 'Reply with exactly OK')?.cy, 690);
    });

    test('真实 WorkBuddy v2.14 布局：非 clickable 的 desc 图标按钮 + 已完成头 + 侧栏历史干扰', () {
      final nodes = <Map<String, dynamic>>[
        // 输入态/底部栏
        ...inputStateNodes(''),
        // 屏幕外侧栏抽屉残留节点（横向在屏幕外）
        node('抽屉里的最近会话标题', l: -900, t: 800, r: -300, b: 860, descOnly: true),
        // 时间戳与用户气泡
        node('12:38', l: 480, t: 310, r: 600, b: 350),
        node('Reply with exactly OK', l: 450, t: 400, r: 1020, b: 540, cls: 'TextView'),
        // 完成状态头
        node('已完成', l: 60, t: 620, r: 220, b: 675, descOnly: true),
        // 回复正文
        node('OK', l: 60, t: 750, r: 150, b: 805, descOnly: true),
        // 工具条纯图标按钮：clickable=false，但 desc 有文字（真机实测特征）
        node('复制', l: 65, t: 845, r: 125, b: 905, clickable: false, descOnly: true),
        node('赞', l: 175, t: 845, r: 235, b: 905, clickable: false, descOnly: true),
        node('踩', l: 285, t: 845, r: 345, b: 905, clickable: false, descOnly: true),
        node('朗读', l: 395, t: 845, r: 455, b: 905, clickable: false, descOnly: true),
        // 工具条之后的杂项（标题节点/历史标题），必须被截断丢弃
        node('回复指定文本 OK', l: 220, t: 110, r: 640, b: 175, descOnly: true),
        node('打招呼与开场对话', l: 50, t: 980, r: 600, b: 1040, descOnly: true),
        node('学生认证', l: 50, t: 1080, r: 400, b: 1140, descOnly: true),
      ];
      final s = WbSnapshot.fromDumpString(dumpJson(nodes: nodes));
      expect(WorkBuddyUiClient.extractReplyFromNodes(s, 'Reply with exactly OK'), 'OK');
      expect(WorkBuddyUiClient.hasCompletionActions(s, 'Reply with exactly OK'), true);
      final copy = WorkBuddyUiClient.findCopyButton(s, 'Reply with exactly OK');
      expect(copy, isNotNull);
      expect(copy!.cy, 875); // 即使 clickable=false 也能按中心坐标点击
    });
  });

  group('WorkBuddyUiClient.ask 模拟全流程', () {
    test('成功路径：打开→关弹窗→输入→发送→轮询→剪贴板全文→回切 PocketAgent', () async {
      final calls = <String>[];
      var inputCalledWith = '';
      var sent = false;
      var pollsAfterSend = 0;
      var copied = false;
      var etPasteText = '';
      var lastClipWrite = '';
      final longReply = List.generate(12, (i) => '第${i + 1}段：WorkBuddy 的详细思考回答内容。').join('\n');

      String simulatedDump() {
        final nodes = <Map<String, dynamic>>[];
        if (!sent) {
          nodes.addAll(inputStateNodes(inputCalledWith));
          return dumpJson(nodes: nodes);
        }
        pollsAfterSend++;
        nodes.addAll(inputStateNodes(etPasteText));
        nodes.add(node('Reply with exactly OK', l: 420, t: 420, r: 1020, b: 490));
        if (pollsAfterSend < 4) {
          nodes.add(node('部分生成内容', l: 48, t: 560, r: 500, b: 630));
          nodes.add(node('停止生成', l: 480, t: 1500, r: 600, b: 1570, clickable: true, descOnly: true));
        } else {
          // 模拟长回复节点文本被截断：节点里只有 lastReply，剪贴板里有完整 longReply
          nodes.add(node('OK\n部分预览…', l: 48, t: 560, r: 980, b: 1100));
          nodes.add(node('复制', l: 48, t: 1140, r: 160, b: 1200, clickable: true));
          nodes.add(node('重新生成', l: 200, t: 1140, r: 360, b: 1200, clickable: true));
        }
        return dumpJson(nodes: nodes);
      }

      Future<String> simInvoker(String method, [Map<String, dynamic>? args]) async {
        calls.add(method);
        if (method == 'dump') return simulatedDump();
        if (method == 'openApp') {
          return jsonEncode({'ok': true, 'package': args?['app']});
        }
        if (method == 'tap') {
          final x = (args?['x'] as num?)?.toInt() ?? 0;
          final y = (args?['y'] as num?)?.toInt() ?? 0;
          if (x == 104 && y == 1170) {
            copied = true;
            return jsonEncode({'ok': true});
          }
          if (x > 880 && y > 1300 && y < 1550) {
            sent = true;
          }
          return jsonEncode({'ok': true});
        }
        if (method == 'inputText') {
          inputCalledWith = (args?['text'] ?? '').toString();
          return jsonEncode({'ok': true, 'method': 'setText'});
        }
        if (method == 'getClipboard') {
          // 模拟 Android 10+ 后台读取剪贴板被系统拦截返回空
          return jsonEncode({'ok': false, 'text': ''});
        }
        if (method == 'pasteClipboard') {
          if (copied) etPasteText = longReply;
          return jsonEncode({'ok': copied, 'text': copied ? longReply : ''});
        }
        if (method == 'clearInputText') {
          etPasteText = '';
          return jsonEncode({'ok': true});
        }
        if (method == 'setClipboard') {
          lastClipWrite = (args?['text'] ?? '').toString();
          return jsonEncode({'ok': true});
        }
        return jsonEncode({'ok': true});
      }

      final client = WorkBuddyUiClient(
        invoker: simInvoker,
        delay: (_) async {},
      );

      final res = await client.ask(
        'Reply with exactly OK',
        timeout: const Duration(seconds: 60),
      );
      expect(res.ok, true, reason: res.error);
      expect(res.viaCopy, true);
      expect(res.reply, longReply);
      expect(calls.contains('pasteClipboard'), true);
      expect(calls.contains('clearInputText'), true);
      expect(lastClipWrite, ''); // 无原剪贴板可读时不覆写
      expect(calls.last, 'openApp'); // 最后切回 PocketAgent
    });

    test('超时无回复：返回 ok=false 且自动切回 PocketAgent', () async {
      var openedCaller = false;
      Future<String> inv(String method, [Map<String, dynamic>? args]) async {
        if (method == 'openApp') {
          if (args?['app'] == WorkBuddyUiClient.callerPackageName) openedCaller = true;
          return jsonEncode({'ok': true});
        }
        if (method == 'tap') return jsonEncode({'ok': true});
        if (method == 'inputText') return jsonEncode({'ok': true});
        if (method == 'dump') {
          // 输入框始终还有文本但从未发出，且无任何回复节点
          return dumpJson(nodes: inputStateNodes('hello'));
        }
        return jsonEncode({'ok': true});
      }

      final client = WorkBuddyUiClient(invoker: inv, delay: (_) async {});
      final res = await client.ask('hello', timeout: const Duration(seconds: 10));
      expect(res.ok, false);
      expect(res.error, contains('超时'));
      expect(openedCaller, true);
    });

    test('无障碍未开启：直接失败并回退，不瞎点', () async {
      final calls = <String>[];
      final client = WorkBuddyUiClient(
        invoker: (m, [a]) async {
          calls.add(m);
          return jsonEncode({'ok': true});
        },
        delay: (_) async {},
        accessibilityChecker: () async => false,
      );
      final res = await client.ask('hello');
      expect(res.ok, false);
      expect(res.error, contains('无障碍'));
      expect(calls.where((e) => e == 'tap').length, 0);
    });
  });
}
