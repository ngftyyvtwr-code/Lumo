import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/dream.dart';
import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/store.dart';

ModelChannel channel(String id) => ModelChannel(
    id: id,
    name: id,
    model: 'model-$id',
    apiKey: 'qa-key',
    baseUrl: 'https://example.test');
void main() {
  test('023 selected model only, one bounded SSE request and no private fields',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final c = channel('chosen')
      ..baseUrl = 'http://127.0.0.1:' + server.port.toString() + '/v1';
    final s = AppStore();
    final p = s.createTaskPlan(title: 'demo', details: 'private')!;
    final calls = <Map>[];
    server.listen((req) async {
      calls.add(jsonDecode(await utf8.decoder.bind(req).join()) as Map);
      final value = jsonEncode({
        'choices': [
          {
            'delta': {
              'content': '{"suggestions":[{"index":1,"nextStep":"ok"}]}'
            }
          }
        ]
      });
      req.response.write('data: $value\n\ndata: [DONE]\n\n');
      await req.response.close();
    });
    final req = DreamRequest(c, [DreamCandidate(p)]);
    expect(await req.run(), {1: 'ok'});
    await expectLater(req.run(), throwsStateError);
    expect(calls.single['model'], 'model-chosen');
    expect(calls.single['max_tokens'], 1024);
    expect(calls.single.containsKey('tools'), false);
    for (final secret in ['private', 'qa-key', p.id]) {
      expect(jsonEncode(calls.single), isNot(contains(secret)));
    }
    expect(p.nextStep, isEmpty);
  });
}
