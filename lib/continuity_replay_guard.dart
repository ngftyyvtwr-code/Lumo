import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'continuity_protocol.dart';

/// Durable, fail-closed replay guard for accepted continuity offers. Entries
/// stay until their signed expiry so a valid transfer ID cannot be reused
/// after app restart. Corrupt state and a full live window reject new offers.
class PersistentContinuityReplayGuard implements ContinuityReplayGuard {
  static const _preferenceKey = 'lumo.continuity.replay.v1';
  static const _maxLiveEntries = 1024;
  static final RegExp _transferIdPattern = RegExp(r'^[A-Za-z0-9._:-]{16,128}$');
  static Future<void> _mutationTail = Future<void>.value();

  final Future<SharedPreferences> Function() loadPreferences;
  final DateTime Function() clock;

  PersistentContinuityReplayGuard({
    Future<SharedPreferences> Function()? loadPreferences,
    DateTime Function()? clock,
  })  : loadPreferences = loadPreferences ?? SharedPreferences.getInstance,
        clock = clock ?? DateTime.now;

  @override
  Future<bool> consumeIfNew(String transferId, int expiresAtMs) async {
    if (!_transferIdPattern.hasMatch(transferId) || expiresAtMs <= 0) {
      return false;
    }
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
        if (active.containsKey(transferId) ||
            active.length >= _maxLiveEntries) {
          return false;
        }
        active[transferId] = expiresAtMs;
        final encoded = jsonEncode({
          'version': 1,
          'entries': active.entries
              .map((entry) => {"id": entry.key, "expiresAtMs": entry.value})
              .toList(growable: false),
        });
        return preferences.setString(_preferenceKey, encoded);
      });
    } catch (_) {
      return false;
    }
  }

  static Map<String, int>? _decode(String raw) {
    try {
      final value = jsonDecode(raw);
      if (value is! Map || value['version'] != 1 || value['entries'] is! List) {
        return null;
      }
      final entries = <String, int>{};
      for (final item in value['entries'] as List) {
        if (item is! Map) return null;
        final id = item['id'];
        final expiry = item['expiresAtMs'];
        if (id is! String ||
            !_transferIdPattern.hasMatch(id) ||
            expiry is! int ||
            expiry <= 0 ||
            entries.containsKey(id)) {
          return null;
        }
        entries[id] = expiry;
      }
      if (entries.length > _maxLiveEntries) return null;
      return entries;
    } catch (_) {
      return null;
    }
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
