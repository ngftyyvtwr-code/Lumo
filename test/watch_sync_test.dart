import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:pocket_agent/astrobox_bridge.dart';
import 'package:pocket_agent/phone_control.dart';
import 'package:pocket_agent/watch_mouse.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('无障碍状态：系统开关已开但服务未绑定 ≠ 已开启', () {
    final waiting = PhoneControlStatus.fromMap(
        {'enabled': true, 'running': false, 'seq': 7, 'changedAt': 123});
    expect(waiting.enabled, isTrue);
    expect(waiting.running, isFalse);
    expect(waiting.ready, isFalse);
    expect(waiting.waitingBind, isTrue);
    expect(waiting.seq, 7);
    expect(waiting.changedAt, 123);

    final ready = PhoneControlStatus.fromMap(
        {'enabled': true, 'running': true, 'seq': 8});
    expect(ready.ready, isTrue);
    expect(ready.waitingBind, isFalse);

    final off = PhoneControlStatus.fromMap({'enabled': false, 'running': false});
    expect(off.ready, isFalse);
    expect(off.waitingBind, isFalse);
    expect(PhoneControlStatus.fromMap(null).ready, isFalse);
  });

  test('原生 onAccessibilityState 推送可驱动设置页实时刷新', () async {
    final events = <PhoneControlStatus>[];
    void onState(PhoneControlStatus s) => events.add(s);
    PhoneControl.addAccessibilityListener(onState);
    const codec = StandardMethodCodec();
    final msg = codec.encodeMethodCall(const MethodCall('onAccessibilityState', {
      'enabled': true,
      'running': true,
      'seq': 12,
      'changedAt': 456,
    }));
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage('pocket_agent/accessibility', msg, (data) {});
    await Future<void>.delayed(Duration.zero);
    PhoneControl.removeAccessibilityListener(onState);
    expect(events.length, 1);
    expect(events.first.ready, isTrue);
    expect(events.first.seq, 12);
    // 移除后不再收到
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage('pocket_agent/accessibility', msg, (data) {});
    await Future<void>.delayed(Duration.zero);
    expect(events.length, 1);
  });

  test('手环连接以真实蓝牙为准：蓝牙关闭时即使 SDK 缓存 connected 也不算连接', () {
    final btOff = WatchMouseStatus.fromMap({
      'ok': true,
      'running': true,
      'band': {'started': true, 'bluetooth_on': false, 'connected': true},
    });
    expect(btOff.bandBluetoothOn, isFalse);
    expect(btOff.bandConnected, isFalse);
    final btOn = WatchMouseStatus.fromMap({
      'ok': true,
      'running': true,
      'band': {'started': true, 'bluetooth_on': true, 'connected': true},
    });
    expect(btOn.bandBluetoothOn, isTrue);
    expect(btOn.bandConnected, isTrue);
  });

  test('AstroBox 连接：插件不可达或未确认真实设备时不算已连接', () {
    final stale = WatchMouseStatus.fromMap({
      'ok': true,
      'running': true,
      'astro': {'connected': true, 'reachable': false, 'exchange': true,
        'interconnect': true, 'watch_active': true, 'mouse_enabled': true},
    });
    expect(stale.astroConnected, isFalse);
    expect(stale.astroActive, isFalse);
    final real = WatchMouseStatus.fromMap({
      'ok': true,
      'running': true,
      'astro': {'connected': true, 'reachable': true, 'exchange': true,
        'interconnect': true, 'watch_active': true, 'mouse_enabled': true},
    });
    expect(real.astroConnected, isTrue);
    expect(real.astroActive, isTrue);
  });

  test('Plugin availability alone never implies a connected band', () {
    final s = AstroBoxBridgeStatus.parse({
      'ok': true, 'devices': [], 'interconnect': true, 'watch_active': true,
    });
    expect(s.interconnect, isFalse);
    expect(s.watchActive, isFalse);
    expect(s.label, contains('未连接'));
  });
  test('Connected, registered and recent watch messages are distinct', () {
    final map = <String,dynamic>{
      'ok': true, 'devices': [' 手环 ', {'name':'手环'}, null, ' '],
    };
    expect(AstroBoxBridgeStatus.parse(map).devices, ['手环']);
    expect(AstroBoxBridgeStatus.parse(map).label, contains('尚未就绪'));
    map['interconnect'] = true;
    expect(AstroBoxBridgeStatus.parse(map).label, contains('等待手环'));
    map['watch_active'] = true;
    expect(AstroBoxBridgeStatus.parse(map).watchActive, isTrue);
  });
  test('Plugin register_error permission denied points to AstroBox interconnect permission', () {
    final s = AstroBoxBridgeStatus.parse({
      'ok': true, 'devices': ['手环'], 'interconnect': false,
      'register_error': 'permission denied',
    });
    expect(s.registerError, 'permission denied');
    expect(s.label, contains('设备互联通信'));
    expect(s.label, contains('允许'));
  });
  test('An invalid health response is not reported as a connection', () {
    for (final value in [false,true]) {
      expect(() => AstroBoxBridgeStatus.parse({'ok':value,'devices':'watch'}),
        throwsA(isA<BridgeIssue>()));
    }
  });
  test('HTTP success requires a positive plugin acknowledgment', () {
    for(final body in ['{}','{"ok":false}', 'invalid', '[]']) {
      expect(() => AstroBoxBridge.parseReply(http.Response(body,200)),
        throwsA(isA<BridgeIssue>()));
    }
    expect(AstroBoxBridge.parseReply(http.Response.bytes(
        utf8.encode('{"ok":true,"device":"小米手环9 Pro"}'),200))['device'],'小米手环9 Pro');
  });
  test('Disconnected, blocked and failed notifications stay distinguishable', () {
    for(final entry in {409:'未连接',403:'允许',502:'蓝牙',500:'500'}.entries) {
      expect(() => AstroBoxBridge.parseReply(http.Response('{}',entry.key)),
        throwsA(isA<BridgeIssue>().having((e) => e.message, 'hint', contains(entry.value))));
    }
  });
  test('Notification length does not split Unicode code points', () {
    expect(AstroBoxBridge.compactText('  A   B\n C '),'A B C');
    expect(AstroBoxBridge.compactText('🌙' * 241), '${'🌙' * 239}…');
  });
  test('Cursor visibility is independent of accessibility or a running service', () {
    final map = {'ok':true,'running':true,'accessibility':true,'visible':false};
    expect(WatchMouseStatus.fromMap(map).running,isTrue);
    expect(WatchMouseStatus.fromMap(map).visible,isFalse);
    expect(WatchMouseStatus.fromMap({...map,'visible':true}).visible,isTrue);
  });
  test('Watch sync and mouse do not infer one another’s connectivity', () {
    final parsed = WatchMouseStatus.fromMap({'ok':true,'running':true,
      'band':{'connected':false,'rx_count':12},'astro':{'connected':true}});
    expect(parsed.bandConnected, isFalse);
    expect(parsed.bandRxCount,12);
  });
}
