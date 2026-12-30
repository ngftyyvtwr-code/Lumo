import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/continuity_pairing_replay_guard.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _inviteId = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
const _otherInviteId = 'BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('pairing invitation is consumed once and stays consumed after restart',
      () async {
    final now = DateTime.utc(2026, 12, 29, 12);
    final first = PersistentContinuityPairingReplayGuard(clock: () => now);
    final expiry = now.add(const Duration(minutes: 5)).millisecondsSinceEpoch;

    expect(await first.consumeIfNew(_inviteId, expiry), isTrue);
    final afterRestart =
        PersistentContinuityPairingReplayGuard(clock: () => now);
    expect(await afterRestart.consumeIfNew(_inviteId, expiry), isFalse);
  });

  test('expired entries are pruned and corrupted state fails closed', () async {
    var now = DateTime.utc(2026, 12, 29, 12);
    final guard = PersistentContinuityPairingReplayGuard(clock: () => now);
    final expiry = now.add(const Duration(minutes: 1)).millisecondsSinceEpoch;
    expect(await guard.consumeIfNew(_inviteId, expiry), isTrue);

    now = now.add(const Duration(minutes: 2));
    expect(
      await guard.consumeIfNew(
        _otherInviteId,
        now.add(const Duration(minutes: 1)).millisecondsSinceEpoch,
      ),
      isTrue,
    );

    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(
      'lumo.continuity.pair.replay.v1',
      '{"version":1,"entries":[{"id":"bad","expiresAtMs":4}]}',
    );
    final corrupted = PersistentContinuityPairingReplayGuard(clock: () => now);
    expect(
      await corrupted.consumeIfNew(
        _inviteId,
        now.add(const Duration(minutes: 1)).millisecondsSinceEpoch,
      ),
      isFalse,
    );
  });
}
