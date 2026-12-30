import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'continuity_pairing.dart';
import 'continuity_serial_queue.dart';

/// Durable one-time use guard for short-lived pairing invitations. Corrupt
/// storage and a full live window fail closed so an old QR cannot be replayed.
class PersistentContinuityPairingReplayGuard
    implements ContinuityPairingReplayGuard {
  static const _preferenceKey = 'lumo.continuity.pair.replay.v1';
  static const _maxLiveEntries = 512;
  static final _idPattern = RegExp(r'^[A-Za-z0-9_-]{32}$');
  static final _queue = ContinuitySerialQueue();

  final Future<SharedPreferences> Function() loadPreferences;
  final DateTime Function() clock;

  PersistentContinuityPairingReplayGuard({
    Future<SharedPreferences> Function()? loadPreferences,
    DateTime Function()? clock,
  })  : loadPreferences = loadPreferences ?? SharedPreferences.getInstance,
        clock = clock ?? DateTime.now;

  @override
  Future<bool> consumeIfNew(String inviteId, int expiresAtMs) async {
    if (!_idPattern.hasMatch(inviteId) || expiresAtMs <= 0) return false;
    try {
      return await _serialize(() async {
        final nowMs = clock().millisecondsSinceEpoch;
        if (expiresAtMs <= nowMs) return false;
        final preferences = await loadPreferences();
        final raw = preferences.getString(_preferenceKey);
        final existing = raw == null ? <String, int>{} : _decode(raw);
        if (existing == null) return false;
        final active = Map<String, int>.fromEntries(
          existing.entries.where((entry) => entry.value > nowMs),
        );
        if (active.containsKey(inviteId) || active.length >= _maxLiveEntries) {
          return false;
        }
        active[inviteId] = expiresAtMs;
        return preferences.setString(
          _preferenceKey,
          jsonEncode({
            'version': 1,
            'entries': active.entries
                .map((entry) => {
                      'id': entry.key,
                      'expiresAtMs': entry.value,
                    })
                .toList(growable: false),
          }),
        );
      });
    } catch (_) {
      return false;
    }
  }

  static Map<String, int>? _decode(String raw) {
    try {
      final json = jsonDecode(raw);
      if (json is! Map || json.length != 2 || json['version'] != 1) {
        return null;
      }
      final rawEntries = json['entries'];
      if (rawEntries is! List || rawEntries.length > _maxLiveEntries) {
        return null;
      }
      final entries = <String, int>{};
      for (final item in rawEntries) {
        if (item is! Map ||
            item.length != 2 ||
            item['id'] is! String ||
            !_idPattern.hasMatch(item['id'] as String) ||
            item['expiresAtMs'] is! int ||
            (item['expiresAtMs'] as int) <= 0 ||
            entries.containsKey(item['id'])) {
          return null;
        }
        entries[item['id'] as String] = item['expiresAtMs'] as int;
      }
      return entries;
    } catch (_) {
      return null;
    }
  }

  Future<T> _serialize<T>(Future<T> Function() operation) =>
      _queue.run(operation);
}
