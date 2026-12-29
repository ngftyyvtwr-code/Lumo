import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'continuity_protocol.dart';
import 'phone_control.dart';

/// Encrypts a pairing key before it reaches preferences. The production
/// implementation below delegates to Android Keystore; tests can inject a
/// deterministic cipher without Android hardware.
abstract interface class ContinuitySecretCipher {
  Future<String?> encrypt(String plaintext);
  Future<String?> decrypt(String ciphertext);
}

class AndroidKeyStoreContinuitySecretCipher implements ContinuitySecretCipher {
  const AndroidKeyStoreContinuitySecretCipher();

  @override
  Future<String?> encrypt(String plaintext) async {
    final encrypted = await PhoneControl.encryptSecret(plaintext);
    return encrypted != null && encrypted.startsWith('enc1:')
        ? encrypted
        : null;
  }

  @override
  Future<String?> decrypt(String ciphertext) async {
    if (!ciphertext.startsWith('enc1:')) return null;
    return PhoneControl.decryptSecret(ciphertext);
  }
}

/// Stores a pairwise device key encrypted at rest. A caller may add a key only
/// after a pairing flow has completed and the user has confirmed the peer.
/// Pairing and key exchange are intentionally implemented by a separate layer.
class EncryptedContinuityPeerKeyStore implements ContinuityPeerKeyLeaseStore {
  static const _preferencePrefix = 'continuity.peer.v1.';

  final ContinuitySecretCipher cipher;
  final Future<SharedPreferences> Function() loadPreferences;
  Future<void> _mutationTail = Future<void>.value();

  EncryptedContinuityPeerKeyStore({
    required this.cipher,
    Future<SharedPreferences> Function()? loadPreferences,
  }) : loadPreferences = loadPreferences ?? SharedPreferences.getInstance;

  /// Returns false unless the user confirmed the completed pairing and the
  /// pairwise key has at least 256 bits. Failed encryption leaves prior trust
  /// material untouched.
  Future<bool> trustPeerKey({
    required String peerDeviceId,
    required List<int> sharedKey,
    required bool userConfirmedPairing,
  }) {
    if (!_validPeerId(peerDeviceId) ||
        sharedKey.length < 32 ||
        !userConfirmedPairing) {
      return Future<bool>.value(false);
    }
    final keyCopy = List<int>.unmodifiable(sharedKey);
    return _serialize(() async {
      final encrypted = await cipher.encrypt(base64Url.encode(keyCopy));
      if (encrypted == null || !encrypted.startsWith('enc1:')) return false;
      final preferences = await loadPreferences();
      return preferences.setString(_preferencePrefix + peerDeviceId, encrypted);
    });
  }

  @override
  Future<List<int>?> keyForPeer(String peerDeviceId) async {
    if (!_validPeerId(peerDeviceId)) return null;
    await _mutationTail;
    try {
      final preferences = await loadPreferences();
      return await _readPeerKey(preferences, peerDeviceId);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<T?> withPeerKey<T>(
    String peerDeviceId,
    Future<T> Function(List<int> key) operation,
  ) {
    if (!_validPeerId(peerDeviceId)) return Future<T?>.value(null);
    return _serialize(() async {
      try {
        final preferences = await loadPreferences();
        final key = await _readPeerKey(preferences, peerDeviceId);
        if (key == null) return null;
        return await operation(key);
      } catch (_) {
        return null;
      }
    });
  }

  /// Revocation removes only the selected peer key. It is serialized with
  /// stores so an in-flight pairing write cannot silently undo revocation.
  Future<bool> revokePeer(String peerDeviceId) {
    if (!_validPeerId(peerDeviceId)) return Future<bool>.value(false);
    return _serialize(() async {
      final preferences = await loadPreferences();
      return preferences.remove(_preferencePrefix + peerDeviceId);
    });
  }

  Future<List<String>> trustedPeerIds() async {
    await _mutationTail;
    try {
      final preferences = await loadPreferences();
      return preferences
          .getKeys()
          .where((key) => key.startsWith(_preferencePrefix))
          .map((key) => key.substring(_preferencePrefix.length))
          .where(_validPeerId)
          .toList(growable: false)
        ..sort();
    } catch (_) {
      return const [];
    }
  }

  Future<List<int>?> _readPeerKey(
    SharedPreferences preferences,
    String peerDeviceId,
  ) async {
    final encrypted = preferences.getString(_preferencePrefix + peerDeviceId);
    if (encrypted == null || !encrypted.startsWith('enc1:')) return null;
    final plaintext = await cipher.decrypt(encrypted);
    if (plaintext == null) return null;
    final key = base64Url.decode(plaintext);
    return key.length >= 32 ? List<int>.unmodifiable(key) : null;
  }

  Future<T> _serialize<T>(Future<T> Function() operation) {
    final result = Completer<T>();
    _mutationTail = _mutationTail.then((_) async {
      try {
        result.complete(await operation());
      } catch (error, stack) {
        result.completeError(error, stack);
      }
    });
    return result.future;
  }
}

bool _validPeerId(String value) =>
    value.isNotEmpty &&
    value.length <= 128 &&
    RegExp(r'^[A-Za-z0-9._:-]+$').hasMatch(value);
