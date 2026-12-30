import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

const _continuityProtocolName = 'lumo.continuity.offer';
const _continuityProtocolVersion = 1;
const _maxHandoffLifetime = Duration(minutes: 10);
const _clockSkew = Duration(seconds: 30);

/// Supplies the pairwise key established by an explicitly approved device
/// pairing flow. Implementations must keep the key in platform protected
/// storage and must not return a key for an untrusted peer.
abstract interface class ContinuityPeerKeyStore {
  Future<List<int>?> keyForPeer(String peerDeviceId);
}

/// Optional atomic key lease. Stores that support this keep revocation and
/// acceptance ordered so an offer cannot be accepted after its key is revoked.
abstract interface class ContinuityPeerKeyLeaseStore
    implements ContinuityPeerKeyStore {
  Future<T?> withPeerKey<T>(
    String peerDeviceId,
    Future<T> Function(List<int> key) operation,
  );
}

/// Atomically persists a transfer ID and expiry after the receiver approves
/// the offer. Production implementations must survive process restart.
abstract interface class ContinuityReplayGuard {
  Future<bool> consumeIfNew(String transferId, int expiresAtMs);
}

enum ContinuityOfferDecision {
  accepted,
  confirmationRequired,
  wrongRecipient,
  notYetValid,
  expired,
  lifetimeTooLong,
  untrustedPeer,
  invalidSignature,
  replayed,
}

/// A small, signed request to continue from a checkpoint on another device.
/// It carries checkpoint identity and digest only, never transcript content,
/// credentials, screenshots, or executable actions.
class ContinuityHandoffOffer {
  final int version;
  final String transferId;
  final String sourceDeviceId;
  final String targetDeviceId;
  final String checkpointId;
  final String checkpointDigest;
  final int issuedAtMs;
  final int expiresAtMs;
  final String nonce;
  final String mac;

  const ContinuityHandoffOffer._({
    required this.version,
    required this.transferId,
    required this.sourceDeviceId,
    required this.targetDeviceId,
    required this.checkpointId,
    required this.checkpointDigest,
    required this.issuedAtMs,
    required this.expiresAtMs,
    required this.nonce,
    required this.mac,
  });

  factory ContinuityHandoffOffer.create({
    required String sourceDeviceId,
    required String targetDeviceId,
    required String checkpointId,
    required String checkpointDigest,
    required List<int> sharedKey,
    DateTime? now,
    Duration lifetime = const Duration(minutes: 5),
  }) {
    _validateId(sourceDeviceId, 'sourceDeviceId');
    _validateId(targetDeviceId, 'targetDeviceId');
    _validateId(checkpointId, 'checkpointId');
    if (sourceDeviceId == targetDeviceId) {
      throw ArgumentError('Source and target devices must differ.');
    }
    if (!_isDigest(checkpointDigest)) {
      throw ArgumentError.value(checkpointDigest, 'checkpointDigest');
    }
    if (sharedKey.length < 32) {
      throw ArgumentError(
          'A paired-device key must contain at least 32 bytes.');
    }
    if (lifetime <= Duration.zero || lifetime > _maxHandoffLifetime) {
      throw ArgumentError.value(lifetime, 'lifetime');
    }

    final issuedAtMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final unsigned = ContinuityHandoffOffer._(
      version: _continuityProtocolVersion,
      transferId: _secureToken(24),
      sourceDeviceId: sourceDeviceId,
      targetDeviceId: targetDeviceId,
      checkpointId: checkpointId,
      checkpointDigest: checkpointDigest.toLowerCase(),
      issuedAtMs: issuedAtMs,
      expiresAtMs: issuedAtMs + lifetime.inMilliseconds,
      nonce: _secureToken(16),
      mac: '',
    );
    return ContinuityHandoffOffer._(
      version: unsigned.version,
      transferId: unsigned.transferId,
      sourceDeviceId: unsigned.sourceDeviceId,
      targetDeviceId: unsigned.targetDeviceId,
      checkpointId: unsigned.checkpointId,
      checkpointDigest: unsigned.checkpointDigest,
      issuedAtMs: unsigned.issuedAtMs,
      expiresAtMs: unsigned.expiresAtMs,
      nonce: unsigned.nonce,
      mac: _sign(unsigned, sharedKey),
    );
  }

  /// Parses only the v1 allow-listed fields. Extra keys are rejected so an
  /// envelope cannot quietly carry transcript or credential fields.
  factory ContinuityHandoffOffer.fromJson(Map<Object?, Object?> json) {
    const expectedKeys = <String>{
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
    };
    if (json.keys.any((key) => key is! String || !expectedKeys.contains(key)) ||
        json.length != expectedKeys.length) {
      throw const FormatException('Unexpected continuity offer fields.');
    }
    if (json['type'] != _continuityProtocolName ||
        json['version'] != _continuityProtocolVersion) {
      throw const FormatException('Unsupported continuity offer version.');
    }

    String stringField(String key, {int maxLength = 128}) {
      final value = json[key];
      if (value is! String || value.isEmpty || value.length > maxLength) {
        throw FormatException('Invalid $key.');
      }
      return value;
    }

    int intField(String key) {
      final value = json[key];
      if (value is! int || value < 0) throw FormatException('Invalid $key.');
      return value;
    }

    final source = stringField('sourceDeviceId');
    final target = stringField('targetDeviceId');
    final checkpointId = stringField('checkpointId');
    final transferId = stringField('transferId');
    final digest = stringField('checkpointDigest', maxLength: 64);
    final nonce = stringField('nonce', maxLength: 32);
    final mac = stringField('mac', maxLength: 64);
    _validateId(source, 'sourceDeviceId');
    _validateId(target, 'targetDeviceId');
    _validateId(checkpointId, 'checkpointId');
    _validateId(transferId, 'transferId');
    if (source == target ||
        !_isDigest(digest) ||
        !RegExp(r'^[A-Za-z0-9_-]{22}$').hasMatch(nonce) ||
        !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(mac)) {
      throw const FormatException('Invalid continuity offer values.');
    }

    return ContinuityHandoffOffer._(
      version: _continuityProtocolVersion,
      transferId: transferId,
      sourceDeviceId: source,
      targetDeviceId: target,
      checkpointId: checkpointId,
      checkpointDigest: digest.toLowerCase(),
      issuedAtMs: intField('issuedAtMs'),
      expiresAtMs: intField('expiresAtMs'),
      nonce: nonce,
      mac: mac,
    );
  }

  factory ContinuityHandoffOffer.decode(String encoded) {
    final value = jsonDecode(encoded);
    if (value is! Map)
      throw const FormatException('Offer must be a JSON object.');
    return ContinuityHandoffOffer.fromJson(Map<Object?, Object?>.from(value));
  }

  Map<String, Object> toJson() => {
        'type': _continuityProtocolName,
        'version': version,
        'transferId': transferId,
        'sourceDeviceId': sourceDeviceId,
        'targetDeviceId': targetDeviceId,
        'checkpointId': checkpointId,
        'checkpointDigest': checkpointDigest,
        'issuedAtMs': issuedAtMs,
        'expiresAtMs': expiresAtMs,
        'nonce': nonce,
        'mac': mac,
      };

  String encode() => jsonEncode(toJson());

  bool authenticates(List<int> key) =>
      key.length >= 32 &&
      _constantTimeEquals(utf8.encode(_sign(this, key)), utf8.encode(mac));

  ContinuityOfferDecision? invalidTime(DateTime now) {
    final nowMs = now.millisecondsSinceEpoch;
    if (issuedAtMs > nowMs + _clockSkew.inMilliseconds) {
      return ContinuityOfferDecision.notYetValid;
    }
    if (expiresAtMs <= nowMs) return ContinuityOfferDecision.expired;
    if (expiresAtMs <= issuedAtMs ||
        expiresAtMs - issuedAtMs > _maxHandoffLifetime.inMilliseconds) {
      return ContinuityOfferDecision.lifetimeTooLong;
    }
    return null;
  }

  List<Object> get _signedFields => [
        _continuityProtocolName,
        version,
        transferId,
        sourceDeviceId,
        targetDeviceId,
        checkpointId,
        checkpointDigest,
        issuedAtMs,
        expiresAtMs,
        nonce,
      ];
}

class ContinuityHandoffVerifier {
  final ContinuityPeerKeyStore keyStore;
  final ContinuityReplayGuard replayGuard;
  final DateTime Function() clock;

  const ContinuityHandoffVerifier({
    required this.keyStore,
    required this.replayGuard,
    this.clock = _systemClock,
  });

  Future<ContinuityOfferDecision> verifyAndAccept(
    ContinuityHandoffOffer offer, {
    required String localDeviceId,
    required bool userConfirmed,
  }) async {
    if (offer.targetDeviceId != localDeviceId) {
      return ContinuityOfferDecision.wrongRecipient;
    }
    final invalid = offer.invalidTime(clock());
    if (invalid != null) return invalid;

    final leaseStore = keyStore;
    if (leaseStore is ContinuityPeerKeyLeaseStore) {
      return await leaseStore.withPeerKey<ContinuityOfferDecision>(
            offer.sourceDeviceId,
            (key) => _verifyWithKey(offer, key, userConfirmed),
          ) ??
          ContinuityOfferDecision.untrustedPeer;
    }
    final key = await keyStore.keyForPeer(offer.sourceDeviceId);
    if (key == null || key.length < 32) {
      return ContinuityOfferDecision.untrustedPeer;
    }
    return _verifyWithKey(offer, key, userConfirmed);
  }

  Future<ContinuityOfferDecision> _verifyWithKey(
    ContinuityHandoffOffer offer,
    List<int> key,
    bool userConfirmed,
  ) async {
    if (key.length < 32) return ContinuityOfferDecision.untrustedPeer;
    if (!offer.authenticates(key)) {
      return ContinuityOfferDecision.invalidSignature;
    }
    final invalid = offer.invalidTime(clock());
    if (invalid != null) return invalid;
    if (!userConfirmed) return ContinuityOfferDecision.confirmationRequired;
    final consumed = await replayGuard.consumeIfNew(
      offer.transferId,
      offer.expiresAtMs,
    );
    return consumed
        ? ContinuityOfferDecision.accepted
        : ContinuityOfferDecision.replayed;
  }
}

String _sign(ContinuityHandoffOffer offer, List<int> key) => base64Url
    .encode(Hmac(sha256, key)
        .convert(utf8.encode(jsonEncode(offer._signedFields)))
        .bytes)
    .replaceAll('=', '');

String _secureToken(int byteCount) {
  final random = Random.secure();
  return base64Url
      .encode(List<int>.generate(byteCount, (_) => random.nextInt(256)))
      .replaceAll('=', '');
}

bool _constantTimeEquals(List<int> left, List<int> right) {
  var mismatch = left.length ^ right.length;
  final count = max(left.length, right.length);
  for (var i = 0; i < count; i++) {
    mismatch |=
        (i < left.length ? left[i] : 0) ^ (i < right.length ? right[i] : 0);
  }
  return mismatch == 0;
}

bool _isDigest(String value) => RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(value);

void _validateId(String value, String field) {
  if (value.isEmpty ||
      value.length > 128 ||
      !RegExp(r'^[A-Za-z0-9._:-]+$').hasMatch(value)) {
    throw ArgumentError.value(value, field);
  }
}

DateTime _systemClock() => DateTime.now();
