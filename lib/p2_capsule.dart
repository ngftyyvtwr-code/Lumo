import 'dart:convert';

import 'package:flutter/services.dart';

abstract interface class P2CapsuleCipher {
  Future<String> encrypt(String plaintext, String passphrase);
  Future<String> decrypt(String ciphertext, String passphrase);
}

/// Passphrase-based Android AES-GCM bridge so an exported capsule can be
/// opened on another device that has the same passphrase.
class AndroidPassphraseCapsuleCipher implements P2CapsuleCipher {
  static const _channel = MethodChannel('pocket_agent/capsule_crypto');

  @override
  Future<String> encrypt(String plaintext, String passphrase) async {
    final value = await _channel.invokeMethod<String>('encrypt', {
      'plaintext': plaintext,
      'passphrase': passphrase,
    });
    if (value == null || value.isEmpty) throw StateError('加密失败');
    return value;
  }

  @override
  Future<String> decrypt(String ciphertext, String passphrase) async {
    final value = await _channel.invokeMethod<String>('decrypt', {
      'ciphertext': ciphertext,
      'passphrase': passphrase,
    });
    if (value == null) throw StateError('解密失败');
    return value;
  }
}

class P2CapsuleCodec {
  static const format = 'lumo-capsule-v1:';
  static const version = 1;
  static const maxPlaintextBytes = 256 * 1024;
  static Future<String> seal({
    required Map<String, dynamic> state,
    required String passphrase,
    required P2CapsuleCipher cipher,
    int? createdAt,
  }) async {
    _validatePassphrase(passphrase);
    if (_containsCredentialKey(state)) {
      throw ArgumentError('胶囊不能包含 API Key、令牌或凭据字段');
    }
    final envelope = jsonEncode({
      'version': version,
      'createdAt': createdAt ?? DateTime.now().millisecondsSinceEpoch,
      'state': state,
    });
    if (utf8.encode(envelope).length > maxPlaintextBytes) {
      throw ArgumentError('胶囊超过 256 KiB 上限');
    }
    final encrypted = await cipher.encrypt(envelope, passphrase);
    if (encrypted.trim().isEmpty) throw StateError('加密器返回空内容');
    return '$format${base64Url.encode(utf8.encode(encrypted))}';
  }

  static Future<Map<String, dynamic>> open({
    required String capsule,
    required String passphrase,
    required P2CapsuleCipher cipher,
  }) async {
    _validatePassphrase(passphrase);
    if (!capsule.startsWith(format) || capsule.length > maxPlaintextBytes * 2) {
      throw const FormatException('胶囊格式无效或过大');
    }
    try {
      final encrypted =
          utf8.decode(base64Url.decode(capsule.substring(format.length)));
      final plaintext = await cipher.decrypt(encrypted, passphrase);
      if (utf8.encode(plaintext).length > maxPlaintextBytes) {
        throw const FormatException('胶囊内容超过大小上限');
      }
      final decoded = jsonDecode(plaintext);
      if (decoded is! Map ||
          decoded['version'] != version ||
          decoded['state'] is! Map) {
        throw const FormatException('胶囊版本不兼容');
      }
      final state = Map<String, dynamic>.from(decoded['state'] as Map);
      if (_containsCredentialKey(state)) {
        throw const FormatException('胶囊包含禁止导入的凭据字段');
      }
      return state;
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('胶囊解密失败或密码不正确');
    }
  }

  static void _validatePassphrase(String value) {
    if (value.length < 12 || value.length > 128) {
      throw ArgumentError('迁移密码长度须为 12–128 个字符');
    }
  }

  static bool _containsCredentialKey(Object? value) {
    final pending = <MapEntry<Object?, int>>[MapEntry(value, 0)];
    var visited = 0;
    while (pending.isNotEmpty) {
      if (++visited > 20000) return true;
      final current = pending.removeLast();
      final item = current.key;
      final depth = current.value;
      if (item is Map) {
        if (depth >= 128) return true;
        for (final entry in item.entries) {
          if (_isSensitiveKey(entry.key.toString())) return true;
          pending.add(MapEntry(entry.value, depth + 1));
        }
      } else if (item is Iterable) {
        if (depth >= 128) return true;
        for (final child in item) {
          pending.add(MapEntry(child, depth + 1));
        }
      }
    }
    return false;
  }

  static bool _isSensitiveKey(String rawKey) {
    final separated = rawKey.replaceAllMapped(
      RegExp(r'([a-z0-9])([A-Z])'),
      (match) => '${match[1]}_${match[2]}',
    );
    final normalized = separated
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    if (normalized.isEmpty) return false;
    final parts =
        normalized.split('_').where((part) => part.isNotEmpty).toList();
    if (parts.any((part) => const {
          'secret',
          'password',
          'passwd',
          'credential',
          'authorization',
        }.contains(part))) {
      return true;
    }
    if (parts.last == 'token') return true;
    return parts.length >= 2 &&
        parts.last == 'key' &&
        const {'api', 'private', 'signing'}.contains(parts[parts.length - 2]);
  }
}
