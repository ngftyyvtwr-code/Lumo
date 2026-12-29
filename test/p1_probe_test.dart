import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'p1_probe.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('P1 persistence, integrity, isolation and layers', () async {
    final map = <String, String>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('pocket_agent/accessibility'), (call) async {
      if (call.method == 'encryptSecret') {
        final k = 'enc1:${map.length}';
        map[k] = call.arguments['text'];
        return k;
      }
      if (call.method == 'decryptSecret') return map[call.arguments['text']];
      return null;
    });
    await probe(print);
  });
}
