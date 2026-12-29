import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/api.dart';
import 'package:pocket_agent/model_nexus.dart';
import 'package:pocket_agent/models.dart';

ModelChannel channel(
  String id, {
  int costTier = 1,
  String privacyTier = 'cloud',
  String baseUrl = 'https://api.example.test/v1',
  String apiKey = 'synthetic-key',
}) =>
    ModelChannel(
      id: id,
      name: id,
      baseUrl: baseUrl,
      apiKey: apiKey,
      model: 'synthetic-model',
      costTier: costTier,
      privacyTier: privacyTier,
    );

void main() {
  test('workstation channel metadata round trips without changing model access',
      () {
    final workstation = ModelChannel(
      id: 'workstation',
      name: 'synthetic PC',
      baseUrl: 'https://192.0.2.10:1234/v1',
      apiKey: 'synthetic-key',
      model: 'synthetic-local-model',
      kind: 'workstation',
      costTier: 0,
      privacyTier: 'local',
    );
    final restored = ModelChannel.fromJson(workstation.toJson());

    expect(restored.isWorkstation, isTrue);
    expect(restored.isWorkBuddyUi, isFalse);
    expect(restored.costTier, 0);
    expect(restored.privacyTier, 'local');
    expect(
      isSecureWorkstationBaseUrl(restored.baseUrl),
      isTrue,
    );
  });

  test('workstation endpoints require HTTPS except for phone loopback', () {
    expect(isSecureWorkstationBaseUrl('https://192.0.2.10:1234/v1'), isTrue);
    expect(isSecureWorkstationBaseUrl('http://localhost:1234/v1'), isTrue);
    expect(isSecureWorkstationBaseUrl('http://127.0.0.1:1234/v1'), isTrue);
    expect(isSecureWorkstationBaseUrl('http://192.168.1.10:1234/v1'), isFalse);
    expect(isSecureWorkstationBaseUrl('ftp://192.0.2.10:1234/v1'), isFalse);
  });

  group('ModelNexusRouter', () {
    final primary = channel('primary', privacyTier: 'cloud');
    final trustedSlow = channel(
      'trusted-slow',
      costTier: 0,
      privacyTier: 'trusted',
    );
    final local = channel(
      'local',
      costTier: 2,
      privacyTier: 'local',
      baseUrl: 'http://127.0.0.1:8080/v1',
    );
    final cheapCloud = channel('cheap-cloud', costTier: 0);
    final channels = [primary, trustedSlow, local, cheapCloud];

    test('keeps configured order for manual policy', () {
      expect(
        ModelNexusRouter.rankFallbacks(
          channels: channels,
          primary: primary,
          policy: ModelRoutePolicy.manual,
        ).map((e) => e.id),
        ['trusted-slow', 'local', 'cheap-cloud'],
      );
    });

    test('cost policy sorts by user estimate, then privacy and latency', () {
      expect(
        ModelNexusRouter.rankFallbacks(
          channels: channels,
          primary: primary,
          policy: ModelRoutePolicy.cost,
          latencyMs: {'trusted-slow': 800, 'cheap-cloud': 900},
        ).map((e) => e.id),
        ['trusted-slow', 'cheap-cloud', 'local'],
      );
    });

    test('privacy policy excludes less private destinations', () {
      expect(
        ModelNexusRouter.rankFallbacks(
          channels: channels,
          primary: trustedSlow,
          policy: ModelRoutePolicy.privacy,
        ).map((e) => e.id),
        ['local'],
      );
    });

    test('latency policy uses measured values and puts unknown last', () {
      expect(
        ModelNexusRouter.rankFallbacks(
          channels: channels,
          primary: primary,
          policy: ModelRoutePolicy.latency,
          latencyMs: {'local': 80, 'trusted-slow': 240},
        ).map((e) => e.id),
        ['local', 'trusted-slow', 'cheap-cloud'],
      );
    });

    test('unavailable and incomplete channels are not failover targets', () {
      final incomplete = channel('incomplete', apiKey: ' ');
      expect(
        ModelNexusRouter.rankFallbacks(
          channels: [...channels, incomplete],
          primary: primary,
          policy: ModelRoutePolicy.manual,
          unavailableIds: {'local'},
        ).map((e) => e.id),
        ['trusted-slow', 'cheap-cloud'],
      );
    });

    test('OpenAI-compatible workstation is routable but WorkBuddy UI is not',
        () {
      final workstation = ModelChannel(
        id: 'workstation',
        name: 'synthetic PC',
        baseUrl: 'https://192.0.2.10:1234/v1',
        apiKey: 'synthetic-key',
        model: 'synthetic-local-model',
        kind: 'workstation',
        privacyTier: 'local',
      );
      final workBuddy = ModelChannel(
        id: 'workbuddy',
        name: 'synthetic UI channel',
        baseUrl: '',
        apiKey: 'workbuddy_ui',
        model: 'workbuddy-ui',
        kind: 'workbuddy_ui',
      );

      expect(
        ModelNexusRouter.rankFallbacks(
          channels: [workBuddy, workstation],
          primary: primary,
          policy: ModelRoutePolicy.manual,
        ).map((e) => e.id),
        ['workstation'],
      );
    });
  });

  group('ModelResponseCache', () {
    test('stores exact plain text requests in memory with expiry', () {
      var now = DateTime.utc(2026, 12, 28);
      final cache = ModelResponseCache(
        now: () => now,
        ttl: const Duration(minutes: 10),
      );
      final requestChannel = channel('a');
      final key = cache.requestKey(
        channel: requestChannel,
        model: requestChannel.model,
        messages: const [
          {'role': 'user', 'content': 'synthetic question'},
        ],
        reasoningEffort: 'none',
      );

      expect(key, isNotNull);
      cache.write(key!, 'synthetic answer');
      expect(cache.read(key), 'synthetic answer');
      now = now.add(const Duration(minutes: 11));
      expect(cache.read(key), isNull);
      expect(cache.length, 0);
    });

    test('does not put the API key in the request key', () {
      final first = channel('same', apiKey: 'synthetic-secret-one');
      final second = channel('same', apiKey: 'synthetic-secret-two');
      String? keyFor(ModelChannel value) => ModelResponseCache().requestKey(
            channel: value,
            model: value.model,
            messages: const [
              {'role': 'user', 'content': 'synthetic question'},
            ],
            reasoningEffort: 'none',
          );

      expect(keyFor(first), keyFor(second));
      expect(keyFor(first), isNot(contains('synthetic-secret')));
    });

    test('excludes tool and image requests', () {
      final value = channel('a');
      final cache = ModelResponseCache();
      expect(
        cache.requestKey(
          channel: value,
          model: value.model,
          messages: const [
            {'role': 'tool', 'content': 'synthetic tool output'},
          ],
          reasoningEffort: 'none',
        ),
        isNull,
      );
      expect(
        cache.requestKey(
          channel: value,
          model: value.model,
          messages: const [
            {
              'role': 'user',
              'content': [
                {'type': 'text', 'text': 'synthetic'},
                {
                  'type': 'image_url',
                  'image_url': {'url': 'synthetic'}
                }
              ]
            },
          ],
          reasoningEffort: 'none',
        ),
        isNull,
      );
    });

    test('evicts the least recently used entry and clear removes all', () {
      final cache = ModelResponseCache(maxEntries: 2);
      cache.write('first', 'one');
      cache.write('second', 'two');
      expect(cache.read('first'), 'one');
      cache.write('third', 'three');
      expect(cache.read('second'), isNull);
      expect(cache.read('first'), 'one');
      cache.clear();
      expect(cache.length, 0);
    });

    test('ApiClient returns an exact cached reply without another request',
        () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var requestCount = 0;
      server.listen((request) async {
        requestCount++;
        request.response.headers.contentType =
            ContentType('text', 'event-stream', charset: 'utf-8');
        request.response.write(
          'data: {"choices":[{"delta":{"content":"synthetic answer"}}]}\n\n'
          'data: [DONE]\n\n',
        );
        await request.response.close();
      });

      final requestChannel = channel(
        'integration',
        baseUrl: 'http://127.0.0.1:${server.port}/v1',
      );
      final messages = <Map<String, dynamic>>[
        {'role': 'user', 'content': 'synthetic cached request'},
      ];
      modelResponseCache.clear();
      try {
        final first = <ChatDelta>[];
        await for (final delta in ApiClient.chatStream(
          channel: requestChannel,
          model: requestChannel.model,
          messages: messages,
          reasoningEffort: 'none',
          useResponseCache: true,
        )) {
          first.add(delta);
        }
        final second = <ChatDelta>[];
        await for (final delta in ApiClient.chatStream(
          channel: requestChannel,
          model: requestChannel.model,
          messages: messages,
          reasoningEffort: 'none',
          useResponseCache: true,
        )) {
          second.add(delta);
        }

        expect(first.map((e) => e.text).join(), 'synthetic answer');
        expect(second.map((e) => e.text).join(), 'synthetic answer');
        expect(second.single.fromCache, isTrue);
        expect(requestCount, 1);
      } finally {
        modelResponseCache.clear();
        await server.close(force: true);
      }
    });
  });
}
