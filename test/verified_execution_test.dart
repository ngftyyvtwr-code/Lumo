import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/astrobox_bridge.dart';
import 'package:pocket_agent/phone_control.dart';
import 'package:pocket_agent/skydive/dsl.dart';
import 'package:pocket_agent/skydive/executor.dart';
import 'package:pocket_agent/skydive/snapshot.dart';

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel('pocket_agent/accessibility');
  late List<String> windows;
  late int launches;
  setUp(() {
    launches = 0;
    windows = [];
    messenger.setMockMethodCallHandler(channel, (c) async {
      if (c.method == 'openApp') {
        launches++;
        return '{"ok":true,"package":"target"}';
      }
      if (c.method == 'foregroundApp') {
        return jsonEncode({'current':windows.isEmpty ? 'old' : windows.removeAt(0),
          'lastExternalPkg':'target'});
      }
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  DslExecutor executor({bool Function()? stop}) => DslExecutor(
    autoApproveAll:true,shouldStop:stop)
    ..debugSetSnapshot(UiSnapshot.fromDump({'package':'old','nodes':[]},1));
  test('stable foreground confirms one launch', () async {
    windows = ['old','target','target'];
    final r = await executor().submit(DslParser.parse('open "target"; done "ok"'));
    expect(r.finished,true);
    expect(r.acks.first.detail['verified'],true);
    expect(launches,1);
  });
  test('transient target and recent list cannot confirm a launch', () async {
    windows = ['target','dialog'];
    final r = await PhoneControl.openVerified('target',attempts:2);
    expect(r['ok'],false);
    expect(r['current'],'dialog');
    expect(launches,1);
  });
  test('wrong foreground suppresses remaining batch including done', () async {
    final r = await executor().submit(DslParser.parse('open "target"; done "ok"'));
    expect(r.finished,false);
    expect(r.acks.single.code,'E13');
    expect(launches,1);
  });
  test('stop interrupts wait before next action', () async {
    var stopped=false;
    final e=executor(stop:()=>stopped);
    final f=e.submit(DslParser.parse('wait 3000; open "target"'));
    await Future<void>.delayed(const Duration(milliseconds:40));
    stopped=true;
    final r=await f.timeout(const Duration(seconds:1));
    expect(r.acks.single.code,'E11');
    expect(launches,0);
  });
  test('disconnected plugin offers reconnect instructions', () {
    expect(AstroBoxBridgeStatus.parse({'ok':true,'devices':[]}).label,contains('连接新手机'));
  });
  test('non-permission registration failure is visible', () {
    expect(AstroBoxBridgeStatus.parse({'ok':true,'devices':['band'],
      'register_error':'not supported'}).label,contains('not supported'));
  });
}
