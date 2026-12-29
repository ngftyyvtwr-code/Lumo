import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/model_comparison.dart';

void main() {
  late HttpServer server;
  ModelChannel channel(String id) => ModelChannel(
      id: id,
      name: id,
      baseUrl: 'http://127.0.0.1:' + server.port.toString() + '/v1',
      apiKey: 'secret-' + id,
      model: id);
  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  });
  tearDown(() async {
    await server.close(force: true);
  });
  test('parallel barrier, partial failure, explicit review and minimal payload',
      () async {
    final calls = <Map>[];
    final barrier = Completer<void>();
    server.listen((req) async {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
      calls.add(body);
      if (calls.length == 3) barrier.complete();
      await barrier.future;
      final model = body['model'];
      if (model == 'bad') {
        req.response.statusCode = 503;
        req.response.write('private-error');
      } else {
        req.response.write(
            'data: {"choices":[{"delta":{"content":"reply-$model","reasoning_content":"hidden"}}]}\n\ndata: [DONE]\n\n');
      }
      await req.response.close();
    });
    final r = ComparisonRound('question', ['a', 'b', 'bad'].map(channel),
        deadline: const Duration(seconds: 4));
    final answers = <Proposal>[];
    await r.compare(answers.add);
    expect(calls.length, 3);
    for (final call in calls) {
      expect(call['messages'], [
        {'role': 'user', 'content': 'question'}
      ]);
      expect(call.containsKey('tools'), false);
    }
    expect(answers.where((a) => a.ok).length, 2);
    expect(answers.singleWhere((a) => !a.ok).error, contains('503'));
    expect((await r.negotiate('a')).answer, 'reply-a');
    expect(calls.length, 4);
    final body = jsonEncode(calls.last);
    expect(body, contains('reply-a'));
    expect(body, contains('reply-b'));
    for (final s in ['secret-', 'hidden', 'private-error']) {
      expect(body, isNot(contains(s)));
    }
  });
  test('timeout and truncated stream excluded from review', () async {
    server.listen((req) async {
      final body = jsonDecode(await utf8.decoder.bind(req).join());
      if (body['model'] == 'a') {
        req.response
            .write('data: {"choices":[{"delta":{"content":"partial"}}]}\n\n');
        await req.response.close();
      }
    });
    final r = ComparisonRound('q', [channel('a'), channel('b')],
        deadline: const Duration(seconds: 1));
    final answers = <Proposal>[];
    await r.compare(answers.add);
    expect(answers.map((e) => e.error), unorderedEquals(['请求超时', '响应中断']));
    expect(() => r.negotiate('a'), throwsStateError);
  });
  test('cancel suppresses all replies', () async {
    final seen = Completer<void>();
    server.listen((req) {
      if (!seen.isCompleted) seen.complete();
    });
    final r = ComparisonRound('q', [channel('a'), channel('b')]);
    final results = <Proposal>[];
    final pending = r.compare(results.add);
    await seen.future;
    r.stop();
    await pending.timeout(const Duration(seconds: 3));
    expect(results, isEmpty);
  });
  test('reject repeated, insecure and UI destinations', () {
    final a = channel('a');
    for (final b in [
      a,
      channel('b')..kind = 'workbuddy_ui',
      channel('c')..baseUrl = 'http://example.test'
    ]) {
      expect(() => ComparisonRound('q', [a, b]), throwsArgumentError);
    }
  });
}
