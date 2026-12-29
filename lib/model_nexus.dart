import 'dart:collection';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'models.dart';

enum ModelRoutePolicy { manual, privacy, cost, latency, balanced }

extension ModelRoutePolicyLabel on ModelRoutePolicy {
  String get label => switch (this) {
        ModelRoutePolicy.manual => '手动优先',
        ModelRoutePolicy.privacy => '隐私优先',
        ModelRoutePolicy.cost => '成本优先',
        ModelRoutePolicy.latency => '低延迟优先',
        ModelRoutePolicy.balanced => '均衡',
      };

  String get storageValue => name;
}

ModelRoutePolicy modelRoutePolicyFrom(Object? value) {
  for (final policy in ModelRoutePolicy.values) {
    if (policy.name == value) return policy;
  }
  return ModelRoutePolicy.manual;
}

String modelCostLabel(int tier) => switch (tier) {
      0 => '低',
      2 => '高',
      _ => '中',
    };

String modelPrivacyLabel(String tier) => switch (tier) {
      'local' => '本机',
      'trusted' => '可信服务',
      _ => '云端',
    };

bool isSecureWorkstationBaseUrl(String baseUrl) {
  final uri = Uri.tryParse(baseUrl.trim());
  if (uri == null ||
      !uri.hasAuthority ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      uri.port < 1 ||
      uri.port > 65535) return false;
  if (uri.scheme == 'https') return true;
  final host = uri.host.toLowerCase().replaceAll(RegExp(r'^\[|\]$'), '');
  return uri.scheme == 'http' &&
      (host == 'localhost' || host == '127.0.0.1' || host == '::1');
}

int _privacyRank(ModelChannel channel) => switch (channel.privacyTier) {
      'local' => 0,
      'trusted' => 1,
      _ => 2,
    };

/// Ranks only configured API channels. The selected primary remains under the
/// user's control; this planner orders opt-in failover destinations.
class ModelNexusRouter {
  static List<ModelChannel> rankFallbacks({
    required List<ModelChannel> channels,
    required ModelChannel primary,
    required ModelRoutePolicy policy,
    Map<String, int> latencyMs = const <String, int>{},
    Set<String> unavailableIds = const <String>{},
  }) {
    final candidates = channels.where((channel) {
      if (channel.id == primary.id || channel.isWorkBuddyUi) return false;
      if (channel.baseUrl.trim().isEmpty ||
          channel.model.trim().isEmpty ||
          channel.apiKey.trim().isEmpty) {
        return false;
      }
      if (unavailableIds.contains(channel.id)) return false;
      // Privacy mode never falls through to a less private destination.
      if (policy == ModelRoutePolicy.privacy &&
          _privacyRank(channel) > _privacyRank(primary)) {
        return false;
      }
      return true;
    }).toList();

    int latency(ModelChannel channel) => latencyMs[channel.id] ?? 1 << 30;
    int compareByCost(ModelChannel a, ModelChannel b) =>
        a.costTier.compareTo(b.costTier);
    int compareByPrivacy(ModelChannel a, ModelChannel b) =>
        _privacyRank(a).compareTo(_privacyRank(b));
    int compareByLatency(ModelChannel a, ModelChannel b) =>
        latency(a).compareTo(latency(b));

    int compare(ModelChannel a, ModelChannel b) {
      var result = 0;
      switch (policy) {
        case ModelRoutePolicy.manual:
          result = 0; // Keep the configured channel order.
        case ModelRoutePolicy.privacy:
          result = compareByPrivacy(a, b);
          if (result == 0) result = compareByCost(a, b);
          if (result == 0) result = compareByLatency(a, b);
        case ModelRoutePolicy.cost:
          result = compareByCost(a, b);
          if (result == 0) result = compareByPrivacy(a, b);
          if (result == 0) result = compareByLatency(a, b);
        case ModelRoutePolicy.latency:
          result = compareByLatency(a, b);
          if (result == 0) result = compareByPrivacy(a, b);
          if (result == 0) result = compareByCost(a, b);
        case ModelRoutePolicy.balanced:
          final aScore = _privacyRank(a) * 40 +
              a.costTier * 12 +
              (latency(a).clamp(0, 30000) ~/ 1000);
          final bScore = _privacyRank(b) * 40 +
              b.costTier * 12 +
              (latency(b).clamp(0, 30000) ~/ 1000);
          result = aScore.compareTo(bScore);
      }
      if (result != 0) return result;
      final configuredOrder =
          channels.indexOf(a).compareTo(channels.indexOf(b));
      return configuredOrder != 0 ? configuredOrder : a.id.compareTo(b.id);
    }

    candidates.sort(compare);
    return candidates;
  }
}

class ModelResponseCache {
  final int maxEntries;
  final Duration ttl;
  final DateTime Function() _now;
  final LinkedHashMap<String, _CachedModelResponse> _entries =
      LinkedHashMap<String, _CachedModelResponse>();

  ModelResponseCache({
    this.maxEntries = 20,
    this.ttl = const Duration(minutes: 10),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  int get length => _entries.length;

  /// Returns a one-way hash only for plain text conversations. Tool calls,
  /// tool output, and multimodal content are deliberately excluded.
  String? requestKey({
    required ModelChannel channel,
    required String model,
    required List<Map<String, dynamic>> messages,
    required String reasoningEffort,
  }) {
    if (channel.isWorkBuddyUi || messages.isEmpty) return null;
    for (final message in messages) {
      final role = message['role'];
      if (role != 'system' && role != 'user' && role != 'assistant') {
        return null;
      }
      if (message['content'] is! String ||
          message.containsKey('tool_calls') ||
          message.containsKey('tool_call_id')) {
        return null;
      }
    }
    final request = jsonEncode(<String, Object?>{
      'channel': channel.id,
      'baseUrl': channel.baseUrl.trim(),
      'model': model,
      'reasoningEffort': reasoningEffort,
      'messages': messages,
    });
    return sha256.convert(utf8.encode(request)).toString();
  }

  String? read(String key) {
    final entry = _entries.remove(key);
    if (entry == null) return null;
    if (!_now().isBefore(entry.expiresAt)) return null;
    _entries[key] = entry;
    return entry.text;
  }

  void write(String key, String text) {
    final value = text.trim();
    if (value.isEmpty || maxEntries <= 0) return;
    _entries.remove(key);
    _entries[key] = _CachedModelResponse(value, _now().add(ttl));
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
  }

  void clear() => _entries.clear();
}

final ModelResponseCache modelResponseCache = ModelResponseCache();

class _CachedModelResponse {
  final String text;
  final DateTime expiresAt;
  const _CachedModelResponse(this.text, this.expiresAt);
}
