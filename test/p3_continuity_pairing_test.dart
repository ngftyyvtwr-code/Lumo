import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/continuity_pairing.dart';

final _now = DateTime.utc(2026, 12, 29, 12);
const _source = 'dev_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _target = 'dev_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const _other = 'dev_cccccccccccccccccccccccccccccccc';

void main() {
  group('P3-031 QR pairing protocol', () {
    test('invitation round-trips only its allow-listed fields', () {
      final invite = ContinuityPairingInvite.create(
        sourceDeviceId: _source,
        now: _now,
      );
      final decoded = ContinuityPairingInvite.decode(invite.encode());

      expect(decoded.toJson(), invite.toJson());
      expect(decoded.sharedKey, hasLength(32));
      expect(decoded.isLiveAt(_now), isTrue);
      expect(decoded.isLiveAt(_now.add(const Duration(minutes: 5))), isFalse);
    });

    test('requires code confirmation and completes a two-way proof', () {
      final invite = ContinuityPairingInvite.create(
        sourceDeviceId: _source,
        now: _now,
      );
      final received = ContinuityPairingInvite.decode(invite.encode());
      expect(
          received.confirmationCode(_target), invite.confirmationCode(_target));
      expect(
        () => ContinuityPairingResponse.create(
          invite: received,
          targetDeviceId: _target,
          userConfirmedCode: false,
          now: _now,
        ),
        throwsStateError,
      );

      final response = ContinuityPairingResponse.create(
        invite: received,
        targetDeviceId: _target,
        userConfirmedCode: true,
        now: _now,
      );
      final scannedResponse =
          ContinuityPairingResponse.decode(response.encode());
      expect(scannedResponse.verifies(invite, _now), isTrue);

      final finish = ContinuityPairingProof.create(
        invite: invite,
        response: scannedResponse,
        kind: 'finish',
        userConfirmedCode: true,
        now: _now,
      );
      final scannedFinish = ContinuityPairingProof.decode(finish.encode());
      expect(
        scannedFinish.verifies(
          received,
          scannedResponse,
          _now,
          expectedKind: 'finish',
        ),
        isTrue,
      );

      final receipt = ContinuityPairingProof.create(
        invite: invite,
        response: scannedResponse,
        kind: 'receipt',
        userConfirmedCode: true,
        now: _now,
      );
      expect(
        receipt.verifies(invite, scannedResponse, _now, expectedKind: 'finish'),
        isFalse,
      );
      expect(
        receipt.verifies(invite, scannedResponse, _now,
            expectedKind: 'receipt'),
        isTrue,
      );
    });

    test('rejects tampered, cross-invite, and expired responses', () {
      final invite = ContinuityPairingInvite.create(
        sourceDeviceId: _source,
        now: _now,
      );
      final response = ContinuityPairingResponse.create(
        invite: invite,
        targetDeviceId: _target,
        userConfirmedCode: true,
        now: _now,
      );
      final altered = ContinuityPairingResponse.decode(
        response.encode().replaceFirst(_target, _other),
      );
      expect(altered.verifies(invite, _now), isFalse);

      final otherInvite = ContinuityPairingInvite.create(
        sourceDeviceId: _source,
        now: _now,
      );
      expect(response.verifies(otherInvite, _now), isFalse);
      expect(
        response.verifies(invite, _now.add(const Duration(minutes: 5))),
        isFalse,
      );
    });

    test('rejects unexpected QR fields', () {
      final invite = ContinuityPairingInvite.create(
        sourceDeviceId: _source,
        now: _now,
      );
      final payload = invite.toJson()..['transcript'] = 'not allowed';
      expect(
        () => ContinuityPairingInvite.decode(jsonEncode(payload)),
        throwsFormatException,
      );
    });
  });
}
