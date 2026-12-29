import 'dart:convert';

import 'phone_control.dart';

const Map<String, String> memoryLayerLabels = {
  'profile': '个人资料',
  'preference': '偏好',
  'project': '项目',
  'fact': '事实',
};

/// Narrow interface so vault encoding can be verified without Android hardware.
abstract class MemoryVaultCipher {
  Future<String?> encrypt(String plaintext);
  Future<String?> decrypt(String ciphertext);
}

/// Uses the app's Android Keystore AES-GCM bridge. No base64/plaintext fallback.
class AndroidKeyStoreMemoryVaultCipher implements MemoryVaultCipher {
  const AndroidKeyStoreMemoryVaultCipher();

  @override
  Future<String?> encrypt(String plaintext) async {
    final value = await PhoneControl.encryptSecret(plaintext);
    return value != null && value.startsWith('enc1:') ? value : null;
  }

  @override
  Future<String?> decrypt(String ciphertext) async {
    if (!ciphertext.startsWith('enc1:')) return null;
    return PhoneControl.decryptSecret(ciphertext);
  }
}

/// Versioned envelope. Each complete record is encrypted, including its layer
/// and timestamps, so SharedPreferences does not reveal memory text or labels.
class MemoryVaultCodec {
  final MemoryVaultCipher cipher;

  const MemoryVaultCodec({required this.cipher});

  Future<String?> encodeRecords(List<Map<String, dynamic>> records) async {
    final encrypted = <Map<String, String>>[];
    try {
      for (final record in records) {
        final blob = await cipher.encrypt(jsonEncode(record));
        if (blob == null || !blob.startsWith('enc1:')) return null;
        encrypted.add({'ciphertext': blob});
      }
      return jsonEncode({'version': 1, 'items': encrypted});
    } catch (_) {
      return null;
    }
  }

  Future<List<Map<String, dynamic>>?> decodeRecords(String raw) async {
    try {
      final root = jsonDecode(raw);
      if (root is! Map || root['version'] != 1 || root['items'] is! List) {
        return null;
      }
      final records = <Map<String, dynamic>>[];
      for (final entry in root['items'] as List) {
        if (entry is! Map || entry['ciphertext'] is! String) return null;
        final blob = entry['ciphertext'] as String;
        if (!blob.startsWith('enc1:')) return null;
        final plaintext = await cipher.decrypt(blob);
        if (plaintext == null) return null;
        final value = jsonDecode(plaintext);
        if (value is! Map) return null;
        records.add(Map<String, dynamic>.from(value));
      }
      return records;
    } catch (_) {
      return null;
    }
  }
}

/// Conservative local compression: normalize whitespace and drop exact
/// duplicates while retaining the first occurrence, layer, order and date.
List<Map<String, dynamic>> compactMemoryRecords(
  List<Map<String, dynamic>> records,
) {
  final seen = <String>{};
  final result = <Map<String, dynamic>>[];
  for (final original in records) {
    final record = Map<String, dynamic>.from(original);
    final text = (record['text'] ?? '').toString();
    final normalized = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    final key =
        '${record['layer'] ?? 'profile'}\u0000${normalized.toLowerCase()}';
    if (normalized.isEmpty || !seen.add(key)) continue;
    record['text'] = normalized;
    result.add(record);
  }
  return result;
}

/// Plain JSON is created only after a user explicitly chooses Export.
String memoryExportJson(
  List<Map<String, dynamic>> records, {
  required DateTime exportedAt,
}) =>
    const JsonEncoder.withIndent('  ').convert({
      'format': 'lumo-memory-export',
      'version': 1,
      'exportedAt': exportedAt.toIso8601String(),
      'items': records,
    });
