import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pocket_agent/continuity_protocol.dart';
import 'package:pocket_agent/continuity_peer_store.dart';

class _TestCipher implements ContinuitySecretCipher {
  bool failEncrypt = false;
  bool failDecrypt = false;

  @override
  Future<String?> encrypt(String plaintext) async => failEncrypt
      ? null
      : 'enc1:test:${base64Url.encode(utf8.encode(plaintext))}';

  @override
  Future<String?> decrypt(String ciphertext) async {
    if (failDecrypt || !ciphertext.startsWith('enc1:test:')) return null;
    try {
      return utf8
          .decode(base64Url.decode(ciphertext.substring('enc1:test:'.length)));
    } catch (_) {
      return null;
    }
  }
}

class _TestReplayGuard implements ContinuityReplayGuard {
  final Set<String> consumed = {};

  @override
  Future<bool> consumeIfNew(String transferId, int expiresAtMs) async =>
      consumed.add(transferId);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('P3-031 encrypted peer key store', () {
    test('stores only cipher output and returns a defensive key copy',
        () async {
      final cipher = _TestCipher();
      final store = EncryptedContinuityPeerKeyStore(cipher: cipher);
      final key = List<int>.generate(32, (index) => index + 1);

      expect(
        await store.trustPeerKey(
          peerDeviceId: 'device_peer_001',
          sharedKey: key,
          userConfirmedPairing: true,
        ),
        isTrue,
      );
      final loaded = await store.keyForPeer('device_peer_001');
      expect(loaded, key);
      expect(await store.trustedPeerIds(), ['device_peer_001']);
      final preferences = await SharedPreferences.getInstance();
      final persisted =
          preferences.getString('continuity.peer.v1.device_peer_001');
      expect(persisted, startsWith('enc1:'));
      expect(persisted, isNot(base64Url.encode(key)));
      expect(() => loaded![0] = 99, throwsUnsupportedError);
      expect(await store.keyForPeer('device_peer_001'), key);
    });

    test('refuses unconfirmed pairing and malformed or weak peer keys',
        () async {
      final store = EncryptedContinuityPeerKeyStore(cipher: _TestCipher());
      expect(
        await store.trustPeerKey(
          peerDeviceId: 'device_peer_001',
          sharedKey: List.filled(32, 7),
          userConfirmedPairing: false,
        ),
        isFalse,
      );
      expect(
        await store.trustPeerKey(
          peerDeviceId: 'device_peer_001',
          sharedKey: List.filled(16, 7),
          userConfirmedPairing: true,
        ),
        isFalse,
      );
      expect(
        await store.trustPeerKey(
          peerDeviceId: 'bad peer id',
          sharedKey: List.filled(32, 7),
          userConfirmedPairing: true,
        ),
        isFalse,
      );
      expect(await store.trustedPeerIds(), isEmpty);
    });

    test('a failed replacement does not overwrite a previously trusted key',
        () async {
      final cipher = _TestCipher();
      final store = EncryptedContinuityPeerKeyStore(cipher: cipher);
      final original = List<int>.filled(32, 4);
      final replacement = List<int>.filled(32, 9);
      await store.trustPeerKey(
        peerDeviceId: 'device_peer_001',
        sharedKey: original,
        userConfirmedPairing: true,
      );
      cipher.failEncrypt = true;

      expect(
        await store.trustPeerKey(
          peerDeviceId: 'device_peer_001',
          sharedKey: replacement,
          userConfirmedPairing: true,
        ),
        isFalse,
      );
      expect(await store.keyForPeer('device_peer_001'), original);
    });

    test('serialized revocation wins over a pending key write', () async {
      final store = EncryptedContinuityPeerKeyStore(cipher: _TestCipher());
      final write = store.trustPeerKey(
        peerDeviceId: 'device_peer_001',
        sharedKey: List<int>.filled(32, 3),
        userConfirmedPairing: true,
      );
      final revoke = store.revokePeer('device_peer_001');

      expect(await write, isTrue);
      expect(await revoke, isTrue);
      expect(await store.keyForPeer('device_peer_001'), isNull);
      expect(await store.trustedPeerIds(), isEmpty);
    });

    test('unreadable ciphertext fails closed and remains available for repair',
        () async {
      final cipher = _TestCipher();
      final store = EncryptedContinuityPeerKeyStore(cipher: cipher);
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString(
        'continuity.peer.v1.device_peer_001',
        'enc1:damaged',
      );
      cipher.failDecrypt = true;

      expect(await store.keyForPeer('device_peer_001'), isNull);
      expect(await store.trustedPeerIds(), ['device_peer_001']);
      expect(
        preferences.getString('continuity.peer.v1.device_peer_001'),
        'enc1:damaged',
      );
    });

    test('revoking a peer key makes its next signed offer untrusted', () async {
      final sharedKey = List<int>.filled(32, 5);
      final store = EncryptedContinuityPeerKeyStore(cipher: _TestCipher());
      await store.trustPeerKey(
        peerDeviceId: 'device_peer_001',
        sharedKey: sharedKey,
        userConfirmedPairing: true,
      );
      final verifier = ContinuityHandoffVerifier(
        keyStore: store,
        replayGuard: _TestReplayGuard(),
      );
      ContinuityHandoffOffer createOffer() => ContinuityHandoffOffer.create(
            sourceDeviceId: 'device_peer_001',
            targetDeviceId: 'device_local_001',
            checkpointId: 'checkpoint_001',
            checkpointDigest: List.filled(64, 'c').join(),
            sharedKey: sharedKey,
          );

      final acceptedOffer = createOffer();
      expect(
        await verifier.verifyAndAccept(
          acceptedOffer,
          localDeviceId: 'device_local_001',
          userConfirmed: false,
        ),
        ContinuityOfferDecision.confirmationRequired,
      );
      expect(
        await verifier.verifyAndAccept(
          acceptedOffer,
          localDeviceId: 'device_local_001',
          userConfirmed: true,
        ),
        ContinuityOfferDecision.accepted,
      );

      final pendingOffer = createOffer();
      expect(
        await verifier.verifyAndAccept(
          pendingOffer,
          localDeviceId: 'device_local_001',
          userConfirmed: false,
        ),
        ContinuityOfferDecision.confirmationRequired,
      );
      await store.revokePeer('device_peer_001');
      expect(
        await verifier.verifyAndAccept(
          pendingOffer,
          localDeviceId: 'device_local_001',
          userConfirmed: true,
        ),
        ContinuityOfferDecision.untrustedPeer,
      );
    });
  });
}
