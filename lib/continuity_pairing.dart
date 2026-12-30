import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

const _pairInviteType = 'lumo.continuity.pair-invite';
const _pairResponseType = 'lumo.continuity.pair-response';
const _pairProofType = 'lumo.continuity.pair-proof';
const _pairVersion = 1;
const _pairLifetime = Duration(minutes: 5);

abstract interface class ContinuityPairingReplayGuard {
  Future<bool> consumeIfNew(String inviteId, int expiresAtMs);
}

/// One-time QR invitation for physically present devices.
///
/// The QR contains a fresh 256-bit pairing key. It must only be scanned by the
/// intended device. Neither the invitation nor its key should be logged or
/// persisted before both users complete the confirmation flow.
class ContinuityPairingInvite {
  final String inviteId;
  final String sourceDeviceId;
  final int createdAtMs;
  final int expiresAtMs;
  final List<int> sharedKey;

  ContinuityPairingInvite._({
    required this.inviteId,
    required this.sourceDeviceId,
    required this.createdAtMs,
    required this.expiresAtMs,
    required List<int> sharedKey,
  }) : sharedKey = List<int>.unmodifiable(sharedKey);

  factory ContinuityPairingInvite.create({
    required String sourceDeviceId,
    DateTime? now,
  }) {
    _validateDeviceId(sourceDeviceId, 'sourceDeviceId');
    final issuedAt = (now ?? DateTime.now()).millisecondsSinceEpoch;
    return ContinuityPairingInvite._(
      inviteId: _randomToken(24),
      sourceDeviceId: sourceDeviceId,
      createdAtMs: issuedAt,
      expiresAtMs: issuedAt + _pairLifetime.inMilliseconds,
      sharedKey: List<int>.generate(32, (_) => Random.secure().nextInt(256)),
    );
  }

  factory ContinuityPairingInvite.decode(String encoded) {
    final json = jsonDecode(encoded);
    if (json is! Map) throw const FormatException('配对码格式错误');
    const keys = <String>{
      'type',
      'version',
      'inviteId',
      'sourceDeviceId',
      'createdAtMs',
      'expiresAtMs',
      'key',
    };
    if (json.length != keys.length ||
        json.keys.any((key) => key is! String || !keys.contains(key)) ||
        json['type'] != _pairInviteType ||
        json['version'] != _pairVersion) {
      throw const FormatException('不支持此配对码');
    }
    final inviteId = json['inviteId'];
    final source = json['sourceDeviceId'];
    final created = json['createdAtMs'];
    final expires = json['expiresAtMs'];
    final key = json['key'];
    if (inviteId is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{32}$').hasMatch(inviteId) ||
        source is! String ||
        created is! int ||
        expires is! int ||
        key is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(key)) {
      throw const FormatException('配对码字段无效');
    }
    _validateDeviceId(source, 'sourceDeviceId');
    final keyBytes = base64Url.decode(base64Url.normalize(key));
    if (keyBytes.length != 32 ||
        expires <= created ||
        expires - created > _pairLifetime.inMilliseconds) {
      throw const FormatException('配对码有效期或密钥无效');
    }
    return ContinuityPairingInvite._(
      inviteId: inviteId,
      sourceDeviceId: source,
      createdAtMs: created,
      expiresAtMs: expires,
      sharedKey: keyBytes,
    );
  }

  Map<String, Object> toJson() => {
        'type': _pairInviteType,
        'version': _pairVersion,
        'inviteId': inviteId,
        'sourceDeviceId': sourceDeviceId,
        'createdAtMs': createdAtMs,
        'expiresAtMs': expiresAtMs,
        'key': base64Url.encode(sharedKey).replaceAll('=', ''),
      };

  String encode() => jsonEncode(toJson());

  String confirmationCode(String targetDeviceId) {
    _validateDeviceId(targetDeviceId, 'targetDeviceId');
    if (sourceDeviceId == targetDeviceId) {
      throw ArgumentError('配对设备必须不同');
    }
    final digest = Hmac(sha256, sharedKey)
        .convert(utf8.encode(jsonEncode([
          'lumo.pair.sas.v1',
          inviteId,
          sourceDeviceId,
          targetDeviceId,
        ])))
        .bytes;
    final value =
        ((digest[0] << 24) | (digest[1] << 16) | (digest[2] << 8) | digest[3]) %
            1000000;
    return value.toString().padLeft(6, '0');
  }

  bool isLiveAt(DateTime now) {
    final milliseconds = now.millisecondsSinceEpoch;
    return createdAtMs <=
            milliseconds + const Duration(seconds: 30).inMilliseconds &&
        expiresAtMs > milliseconds &&
        expiresAtMs - createdAtMs <= _pairLifetime.inMilliseconds;
  }
}

/// Responder proof. It can only be created after the user compares the code.
class ContinuityPairingResponse {
  final String inviteId;
  final String sourceDeviceId;
  final String targetDeviceId;
  final int expiresAtMs;
  final String mac;

  const ContinuityPairingResponse._({
    required this.inviteId,
    required this.sourceDeviceId,
    required this.targetDeviceId,
    required this.expiresAtMs,
    required this.mac,
  });

  factory ContinuityPairingResponse.create({
    required ContinuityPairingInvite invite,
    required String targetDeviceId,
    required bool userConfirmedCode,
    DateTime? now,
  }) {
    if (!userConfirmedCode) throw StateError('需要先确认两台设备上的配对码');
    _requireLive(invite, now ?? DateTime.now());
    _validateDeviceId(targetDeviceId, 'targetDeviceId');
    if (targetDeviceId == invite.sourceDeviceId) {
      throw ArgumentError('配对设备必须不同');
    }
    final unsigned = ContinuityPairingResponse._(
      inviteId: invite.inviteId,
      sourceDeviceId: invite.sourceDeviceId,
      targetDeviceId: targetDeviceId,
      expiresAtMs: invite.expiresAtMs,
      mac: '',
    );
    return ContinuityPairingResponse._(
      inviteId: unsigned.inviteId,
      sourceDeviceId: unsigned.sourceDeviceId,
      targetDeviceId: unsigned.targetDeviceId,
      expiresAtMs: unsigned.expiresAtMs,
      mac: _sign(invite.sharedKey, 'response', unsigned._signedFields),
    );
  }

  factory ContinuityPairingResponse.decode(String encoded) {
    final json = jsonDecode(encoded);
    if (json is! Map) throw const FormatException('配对回应格式错误');
    const keys = <String>{
      'type',
      'version',
      'inviteId',
      'sourceDeviceId',
      'targetDeviceId',
      'expiresAtMs',
      'mac',
    };
    if (json.length != keys.length ||
        json.keys.any((key) => key is! String || !keys.contains(key)) ||
        json['type'] != _pairResponseType ||
        json['version'] != _pairVersion) {
      throw const FormatException('不支持此配对回应');
    }
    final inviteId = json['inviteId'];
    final source = json['sourceDeviceId'];
    final target = json['targetDeviceId'];
    final expiry = json['expiresAtMs'];
    final mac = json['mac'];
    if (inviteId is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{32}$').hasMatch(inviteId) ||
        source is! String ||
        target is! String ||
        expiry is! int ||
        mac is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(mac)) {
      throw const FormatException('配对回应字段无效');
    }
    _validateDeviceId(source, 'sourceDeviceId');
    _validateDeviceId(target, 'targetDeviceId');
    if (source == target) throw const FormatException('设备标识重复');
    return ContinuityPairingResponse._(
      inviteId: inviteId,
      sourceDeviceId: source,
      targetDeviceId: target,
      expiresAtMs: expiry,
      mac: mac,
    );
  }

  Map<String, Object> toJson() => {
        'type': _pairResponseType,
        'version': _pairVersion,
        'inviteId': inviteId,
        'sourceDeviceId': sourceDeviceId,
        'targetDeviceId': targetDeviceId,
        'expiresAtMs': expiresAtMs,
        'mac': mac,
      };

  String encode() => jsonEncode(toJson());

  bool verifies(ContinuityPairingInvite invite, DateTime now) {
    if (!invite.isLiveAt(now) ||
        inviteId != invite.inviteId ||
        sourceDeviceId != invite.sourceDeviceId ||
        expiresAtMs != invite.expiresAtMs) {
      return false;
    }
    return _constantTimeEquals(
      utf8.encode(mac),
      utf8.encode(_sign(invite.sharedKey, 'response', _signedFields)),
    );
  }

  List<Object> get _signedFields => [
        inviteId,
        sourceDeviceId,
        targetDeviceId,
        expiresAtMs,
      ];
}

/// Finish and receipt proofs make the two-device confirmation explicit.
class ContinuityPairingProof {
  final String kind;
  final String inviteId;
  final String sourceDeviceId;
  final String targetDeviceId;
  final int expiresAtMs;
  final String mac;

  const ContinuityPairingProof._({
    required this.kind,
    required this.inviteId,
    required this.sourceDeviceId,
    required this.targetDeviceId,
    required this.expiresAtMs,
    required this.mac,
  });

  factory ContinuityPairingProof.create({
    required ContinuityPairingInvite invite,
    required ContinuityPairingResponse response,
    required String kind,
    required bool userConfirmedCode,
    DateTime? now,
  }) {
    if (kind != 'finish' && kind != 'receipt') {
      throw ArgumentError.value(kind, 'kind');
    }
    if (!userConfirmedCode ||
        !response.verifies(invite, now ?? DateTime.now())) {
      throw StateError('配对回应无效或尚未由用户确认');
    }
    final unsigned = ContinuityPairingProof._(
      kind: kind,
      inviteId: invite.inviteId,
      sourceDeviceId: invite.sourceDeviceId,
      targetDeviceId: response.targetDeviceId,
      expiresAtMs: invite.expiresAtMs,
      mac: '',
    );
    return ContinuityPairingProof._(
      kind: kind,
      inviteId: unsigned.inviteId,
      sourceDeviceId: unsigned.sourceDeviceId,
      targetDeviceId: unsigned.targetDeviceId,
      expiresAtMs: unsigned.expiresAtMs,
      mac: _sign(invite.sharedKey, kind, unsigned._signedFields),
    );
  }

  factory ContinuityPairingProof.decode(String encoded) {
    final json = jsonDecode(encoded);
    if (json is! Map) throw const FormatException('确认码格式错误');
    const keys = <String>{
      'type',
      'version',
      'kind',
      'inviteId',
      'sourceDeviceId',
      'targetDeviceId',
      'expiresAtMs',
      'mac',
    };
    if (json.length != keys.length ||
        json.keys.any((key) => key is! String || !keys.contains(key)) ||
        json['type'] != _pairProofType ||
        json['version'] != _pairVersion) {
      throw const FormatException('不支持此确认码');
    }
    final kind = json['kind'];
    final inviteId = json['inviteId'];
    final source = json['sourceDeviceId'];
    final target = json['targetDeviceId'];
    final expiry = json['expiresAtMs'];
    final mac = json['mac'];
    if ((kind != 'finish' && kind != 'receipt') ||
        inviteId is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{32}$').hasMatch(inviteId) ||
        source is! String ||
        target is! String ||
        expiry is! int ||
        mac is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(mac)) {
      throw const FormatException('确认码字段无效');
    }
    _validateDeviceId(source, 'sourceDeviceId');
    _validateDeviceId(target, 'targetDeviceId');
    if (source == target) throw const FormatException('设备标识重复');
    return ContinuityPairingProof._(
      kind: kind as String,
      inviteId: inviteId,
      sourceDeviceId: source,
      targetDeviceId: target,
      expiresAtMs: expiry,
      mac: mac,
    );
  }

  Map<String, Object> toJson() => {
        'type': _pairProofType,
        'version': _pairVersion,
        'kind': kind,
        'inviteId': inviteId,
        'sourceDeviceId': sourceDeviceId,
        'targetDeviceId': targetDeviceId,
        'expiresAtMs': expiresAtMs,
        'mac': mac,
      };

  String encode() => jsonEncode(toJson());

  bool verifies(
    ContinuityPairingInvite invite,
    ContinuityPairingResponse response,
    DateTime now, {
    required String expectedKind,
  }) {
    if (!invite.isLiveAt(now) ||
        !response.verifies(invite, now) ||
        kind != expectedKind ||
        inviteId != invite.inviteId ||
        sourceDeviceId != invite.sourceDeviceId ||
        targetDeviceId != response.targetDeviceId ||
        expiresAtMs != invite.expiresAtMs) {
      return false;
    }
    return _constantTimeEquals(
      utf8.encode(mac),
      utf8.encode(_sign(invite.sharedKey, kind, _signedFields)),
    );
  }

  List<Object> get _signedFields => [
        inviteId,
        sourceDeviceId,
        targetDeviceId,
        expiresAtMs,
      ];
}

String _sign(List<int> key, String purpose, List<Object> fields) => base64Url
    .encode(Hmac(sha256, key)
        .convert(utf8.encode(jsonEncode(['lumo.pair.$purpose.v1', ...fields])))
        .bytes)
    .replaceAll('=', '');

String _randomToken(int byteCount) {
  final secureRandom = Random.secure();
  return base64Url
      .encode(List<int>.generate(byteCount, (_) => secureRandom.nextInt(256)))
      .replaceAll('=', '');
}

void _requireLive(ContinuityPairingInvite invite, DateTime now) {
  if (!invite.isLiveAt(now)) throw StateError('配对码已失效，请重新生成');
}

void _validateDeviceId(String value, String field) {
  if (!RegExp(r'^dev_[A-Za-z0-9_-]{32}$').hasMatch(value)) {
    throw ArgumentError.value(value, field, '设备标识无效');
  }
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
