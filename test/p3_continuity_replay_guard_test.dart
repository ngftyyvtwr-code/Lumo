import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pocket_agent/continuity_replay_guard.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  var now = DateTime.utc(2026, 12, 28, 12);

  setUp(() {
    now = DateTime.utc(2026, 12, 28, 12);
    SharedPreferences.setMockInitialValues({});
  });

  PersistentContinuityReplayGuard guard() =>
      PersistentContinuityReplayGuard(clock: () => now);

  group('P3-031 persistent replay guard', () {
    test('consumes an accepted transfer ID once, including after store reload',
        () async {
      final expiresAt =
          now.add(const Duration(minutes: 5)).millisecondsSinceEpoch;
      expect(
          await guard().consumeIfNew('transfer_id_0000001', expiresAt), isTrue);
      expect(await guard().consumeIfNew('transfer_id_0000001', expiresAt),
          isFalse);
    });

    test('serializes concurrent claims from separate guard objects', () async {
      final expiresAt =
          now.add(const Duration(minutes: 5)).millisecondsSinceEpoch;
      final results = await Future.wait([
        guard().consumeIfNew('transfer_id_concurrent1', expiresAt),
        guard().consumeIfNew('transfer_id_concurrent1', expiresAt),
      ]);
      expect(results.where((result) => result).length, 1);
    });

    test('prunes expired IDs before accepting a new live claim', () async {
      final replayGuard = guard();
      final firstExpiry =
          now.add(const Duration(minutes: 1)).millisecondsSinceEpoch;
      expect(
          await replayGuard.consumeIfNew('transfer_id_expired01', firstExpiry),
          isTrue);

      now = now.add(const Duration(minutes: 2));
      final nextExpiry =
          now.add(const Duration(minutes: 1)).millisecondsSinceEpoch;
      expect(
          await replayGuard.consumeIfNew('transfer_id_expired01', nextExpiry),
          isTrue);
    });

    test('rejects expired requests and malformed IDs', () async {
      final expiresAt =
          now.add(const Duration(minutes: 5)).millisecondsSinceEpoch;
      expect(await guard().consumeIfNew('short', expiresAt), isFalse);
      expect(
          await guard().consumeIfNew(
              'transfer_id_expired02', now.millisecondsSinceEpoch),
          isFalse);
    });

    test('corrupt persisted state fails closed and is left for repair',
        () async {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString('lumo.continuity.replay.v1', '{bad json');
      final expiresAt =
          now.add(const Duration(minutes: 5)).millisecondsSinceEpoch;

      expect(await guard().consumeIfNew('transfer_id_corrupt001', expiresAt),
          isFalse);
      expect(preferences.getString('lumo.continuity.replay.v1'), '{bad json');
    });
  });
}
