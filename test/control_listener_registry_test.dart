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
}
