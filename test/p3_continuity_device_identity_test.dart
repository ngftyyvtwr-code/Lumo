import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/continuity_device_identity.dart';

const _channel = MethodChannel('pocket_agent/continuity_identity');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  var nativeCalls = 0;
  var nativeValue = 'dev_AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';

  setUp(() {
    nativeCalls = 0;
    nativeValue = 'dev_AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
      nativeCalls++;
      expect(call.method, 'currentDeviceId');
      return nativeValue;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  group('P3-031 local device identity', () {
    test('coalesces concurrent first-use calls into one native request',
        () async {
      final store = ContinuityDeviceIdentityStore(channel: _channel);
      final ids = await Future.wait(
        List<Future<String>>.generate(20, (_) => store.currentDeviceId()),
      );

      expect(ids.toSet(), {nativeValue});
      expect(ids.first, matches(RegExp(r'^dev_[A-Za-z0-9_-]{32}$')));
      expect(nativeCalls, 1);
    });

    test('a new store reuses the stable native identity', () async {
      final first = await ContinuityDeviceIdentityStore(channel: _channel)
          .currentDeviceId();
      final second = await ContinuityDeviceIdentityStore(channel: _channel)
          .currentDeviceId();
      expect(second, first);
      expect(nativeCalls, 2);
    });

    test('rejects a malformed native identity', () async {
      nativeValue = 'phone-serial-must-not-be-used';
      await expectLater(
        ContinuityDeviceIdentityStore(channel: _channel).currentDeviceId(),
        throwsFormatException,
      );
    });
  });
}
