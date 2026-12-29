import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/continuity_protocol.dart';

class _Keys implements ContinuityPeerKeyStore {
  final Map<String, List<int>> values;
  _Keys(this.values);

  @override
  Future<List<int>?> keyForPeer(String peerDeviceId) async =>
      values[peerDeviceId];
}

class _ReplayGuard implements ContinuityReplayGuard {
  final Set<String> consumed = {};

  @override
  Future<bool> consumeIfNew(String transferId, int expiresAtMs) async =>
      consumed.add(transferId);
}

final _now = DateTime.utc(2026, 12, 28, 12);
final _key = List<int>.generate(32, (index) => index);

ContinuityHandoffOffer _offer({
  DateTime? now,
  Duration lifetime = const Duration(minutes: 5),
  List<int>? key,
}) =>
    ContinuityHandoffOffer.create(
      sourceDeviceId: 'device_source_001',
      targetDeviceId: 'device_target_001',
      checkpointId: 'checkpoint_001',
      checkpointDigest: List.filled(64, 'a').join(),
      sharedKey: key ?? _key,
      now: now ?? _now,
      lifetime: lifetime,
    );

ContinuityHandoffVerifier _verifier({
  DateTime? now,
  List<int>? key,
  bool provideKey = true,
  _ReplayGuard? replay,
}) =>
    ContinuityHandoffVerifier(
      keyStore: _Keys({
        if (provideKey) 'device_source_001': key ?? _key,
      }),
      replayGuard: replay ?? _ReplayGuard(),
      clock: () => now ?? _now,
    );

void main() {
  group('P3-031 continuity handoff offer', () {
    test('round-trips v1 allow-listed fields and accepts a confirmed offer',
        () async {
      final offer = _offer();
      final decoded = ContinuityHandoffOffer.decode(offer.encode());
      expect(decoded.toJson(), offer.toJson());

      final decision = await _verifier().verifyAndAccept(
        decoded,
        localDeviceId: 'device_target_001',
        userConfirmed: true,
      );
      expect(decision, ContinuityOfferDecision.accepted);
    });

    test('requires user confirmation before consuming the transfer ID',
        () async {
      final offer = _offer();
      final replay = _ReplayGuard();
      final verifier = _verifier(replay: replay);

      expect(
        await verifier.verifyAndAccept(
          offer,
          localDeviceId: 'device_target_001',
          userConfirmed: false,
        ),
        ContinuityOfferDecision.confirmationRequired,
      );
      expect(replay.consumed, isEmpty);
      expect(
        await verifier.verifyAndAccept(
          offer,
          localDeviceId: 'device_target_001',
          userConfirmed: true,
        ),
        ContinuityOfferDecision.accepted,
      );
    });

    test('rejects a different recipient, expired offer and future offer',
        () async {
      final offer = _offer();
      expect(
        await _verifier().verifyAndAccept(
          offer,
          localDeviceId: 'device_someone_else_001',
          userConfirmed: true,
        ),
        ContinuityOfferDecision.wrongRecipient,
      );
      expect(
        await _verifier(now: _now.add(const Duration(minutes: 5)))
            .verifyAndAccept(
          offer,
          localDeviceId: 'device_target_001',
          userConfirmed: true,
        ),
        ContinuityOfferDecision.expired,
      );

      final futureOffer = _offer(now: _now.add(const Duration(minutes: 1)));
      expect(
        await _verifier().verifyAndAccept(
          futureOffer,
          localDeviceId: 'device_target_001',
          userConfirmed: true,
        ),
        ContinuityOfferDecision.notYetValid,
      );
    });

    test('rejects excessive lifetime, untrusted peers and invalid signatures',
        () async {
      final offer = _offer();
      final tooLong = ContinuityHandoffOffer.fromJson({
        ...offer.toJson(),
        'expiresAtMs':
            offer.issuedAtMs + const Duration(minutes: 11).inMilliseconds,
      });
      expect(
        await _verifier().verifyAndAccept(
          tooLong,
          localDeviceId: 'device_target_001',
          userConfirmed: true,
        ),
        ContinuityOfferDecision.lifetimeTooLong,
      );
      expect(
        await _verifier(provideKey: false).verifyAndAccept(
          offer,
          localDeviceId: 'device_target_001',
          userConfirmed: true,
        ),
        ContinuityOfferDecision.untrustedPeer,
      );

      final changedDigest = ContinuityHandoffOffer.fromJson({
        ...offer.toJson(),
        'checkpointDigest': List.filled(64, 'b').join(),
      });
      expect(
        await _verifier().verifyAndAccept(
          changedDigest,
          localDeviceId: 'device_target_001',
          userConfirmed: true,
        ),
        ContinuityOfferDecision.invalidSignature,
      );
    });

    test('rejects replay after first accepted handoff', () async {
      final offer = _offer();
      final verifier = _verifier();
      expect(
        await verifier.verifyAndAccept(
          offer,
          localDeviceId: 'device_target_001',
          userConfirmed: true,
        ),
        ContinuityOfferDecision.accepted,
      );
      expect(
        await verifier.verifyAndAccept(
          offer,
          localDeviceId: 'device_target_001',
          userConfirmed: true,
        ),
        ContinuityOfferDecision.replayed,
      );
    });

    test('rejects unknown fields and does not include private content', () {
      final offer = _offer();
      final map = offer.toJson();
      expect(
          map.keys,
          containsAll([
            'type',
            'version',
            'transferId',
            'sourceDeviceId',
            'targetDeviceId',
            'checkpointId',
            'checkpointDigest',
            'issuedAtMs',
            'expiresAtMs',
            'nonce',
            'mac',
          ]));
      expect(map.keys, isNot(contains('messages')));
      expect(map.keys, isNot(contains('apiKey')));
      expect(map.keys, isNot(contains('screenshot')));
      expect(
        () => ContinuityHandoffOffer.fromJson({...map, 'messages': 'private'}),
        throwsFormatException,
      );
    });

    test('requires a strong paired key and a bounded validity window', () {
      expect(
        () => _offer(key: List.filled(16, 1)),
        throwsArgumentError,
      );
      expect(
        () => _offer(lifetime: const Duration(minutes: 11)),
        throwsArgumentError,
      );
    });
  });
}
