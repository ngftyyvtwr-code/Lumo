import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/phone_control.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('旧页面晚 dispose 不会误清新页面已注册的通知栏控制回调', () async {
    final eventsA = <Map<String, dynamic>>[];
    final eventsB = <Map<String, dynamic>>[];
    void onA(Map<String, dynamic> e) => eventsA.add(e);
    void onB(Map<String, dynamic> e) => eventsB.add(e);

    PhoneControl.addControlListener(onA);
    PhoneControl.addControlListener(onB);
    // 模拟 Flutter 重建 ChatPage：新 State initState 先跑，旧 State dispose 后跑
    PhoneControl.removeControlListener(onA);

    const codec = StandardMethodCodec();
    final msg = codec.encodeMethodCall(const MethodCall('onControlEvent', {
      'type': 'stopTask',
      'source': '通知栏',
      'token': 'tk1',
    }));
    final binding = TestDefaultBinaryMessengerBinding.instance;
    await binding.defaultBinaryMessenger.handlePlatformMessage(
      'pocket_agent/accessibility',
      msg,
      (data) {},
    );
    await Future<void>.delayed(Duration.zero);

    expect(eventsA, isEmpty);
    expect(eventsB.length, 1);
    expect(eventsB.first['type'], 'stopTask');
    expect(eventsB.first['source'], '通知栏');

    PhoneControl.removeControlListener(onB);
  });

  test('一个监听器失败不会阻止后续监听器收到控制事件', () async {
    var laterListenerCalled = false;
    void failingListener(Map<String, dynamic> _) {
      throw StateError('synthetic listener failure');
    }

    void laterListener(Map<String, dynamic> _) {
      laterListenerCalled = true;
    }

    PhoneControl.addControlListener(failingListener);
    PhoneControl.addControlListener(laterListener);
    addTearDown(() {
      PhoneControl.removeControlListener(failingListener);
      PhoneControl.removeControlListener(laterListener);
    });

    const codec = StandardMethodCodec();
    final msg = codec.encodeMethodCall(const MethodCall('onControlEvent', {
      'type': 'pauseTask',
      'source': 'synthetic-test',
    }));
    final binding = TestDefaultBinaryMessengerBinding.instance;
    await binding.defaultBinaryMessenger.handlePlatformMessage(
      'pocket_agent/accessibility',
      msg,
      (data) {},
    );
    await Future<void>.delayed(Duration.zero);

    expect(laterListenerCalled, isTrue);
  });

  test('无障碍撤权或服务解绑会中止活动任务，未运行任务不受影响', () async {
    expect(
      shouldStopForAccessibilityLoss(
        status: const PhoneControlStatus(enabled: false, running: false),
        taskActive: true,
      ),
      isTrue,
    );
    expect(
      shouldStopForAccessibilityLoss(
        status: const PhoneControlStatus(enabled: true, running: false),
        taskActive: true,
      ),
      isTrue,
    );
    expect(
      shouldStopForAccessibilityLoss(
        status: const PhoneControlStatus(enabled: true, running: true),
        taskActive: true,
      ),
      isFalse,
    );
    expect(
      shouldStopForAccessibilityLoss(
        status: const PhoneControlStatus(enabled: false, running: false),
        taskActive: false,
      ),
      isFalse,
    );
  });

  test('原生无障碍撤权事件到达活动监听器', () async {
    PhoneControlStatus? latest;
    void listener(PhoneControlStatus status) => latest = status;
    PhoneControl.addAccessibilityListener(listener);
    addTearDown(() => PhoneControl.removeAccessibilityListener(listener));

    const codec = StandardMethodCodec();
    final msg =
        codec.encodeMethodCall(const MethodCall('onAccessibilityState', {
      'enabled': false,
      'running': false,
      'seq': 3,
    }));
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage('pocket_agent/accessibility', msg, (_) {});
    await Future<void>.delayed(Duration.zero);

    expect(latest?.enabled, isFalse);
    expect(latest?.running, isFalse);
    expect(latest?.seq, 3);
  });
}
