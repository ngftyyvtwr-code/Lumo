import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/api.dart';
import 'package:pocket_agent/models.dart';

void main() {
  test('015 workstation disconnect classification and reconnection', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var hits = 0;
    server.listen((req) async {
      await req.drain<void>();
      if (++hits == 1) {
        (await req.response.detachSocket(writeHeaders: false)).destroy();
        return;
      }
      req.response.headers.contentType = ContentType('text', 'event-stream');
      req.response.write(
          'data: {"choices":[{"delta":{"content":"recovered"}}]}\n\ndata: [DONE]\n\n');
      await req.response.close();
    });
    final c = ModelChannel(
        id: 'pc',
        name: 'pc',
        kind: 'workstation',
        model: 'qa',
        baseUrl: 'http://127.0.0.1:' + server.port.toString() + '/v1',
        apiKey: 'synthetic');
    Future<String> send() => ApiClient.chatStream(
            channel: c,
            model: c.model,
            messages: [
              {'role': 'user', 'content': 'qa'}
            ],
            reasoningEffort: 'none')
        .map((e) => e.text)
        .join();
    await expectLater(
        send(), throwsA(predicate((e) => isRetryableApiError(e!))));
    expect(await send(), 'recovered');
    expect(hits, 2);
  });

  test(
      '015 premature EOF never turns a partial workstation result into success',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var count = 0;
    server.listen((req) async {
      await req.drain<void>();
      req.response.headers.contentType = ContentType('text', 'event-stream');
      if (++count == 1) {
        req.response.write(
            'data: {"choices":[{"delta":{"content":"incomplete"}}]}\n\n');
      } else {
        req.response.write(
            'data: {"choices":[{"delta":{"content":"recovered"}}]}\n\ndata: [DONE]\n\n');
      }
      await req.response.close();
    });
    final c = ModelChannel(
        id: 'pc',
        name: 'pc',
        kind: 'workstation',
        model: 'local',
        baseUrl: 'http://127.0.0.1:${server.port}/v1',
        apiKey: 'synthetic');
    Future<String> send() => ApiClient.chatStream(
            channel: c,
            model: c.model,
            messages: const [
              {'role': 'user', 'content': 'synthetic'}
            ],
            useResponseCache: true)
        .map((d) => d.text)
        .join();
    await expectLater(
        send(), throwsA(predicate((e) => isRetryableApiError(e!))));
    expect(await send(), 'recovered');
    expect(await send(), 'recovered');
    expect(count, 2);
  });

  test(
      '015 anonymous, nonlocal cleartext and redirected workstation requests are rejected',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var hits = 0;
    server.listen((req) async {
      hits++;
      await req.drain<void>();
      if (req.uri.path.endsWith('models')) {
        await req.response
            .redirect(Uri.parse('http://127.0.0.1:${server.port}/blocked'));
      } else {
        req.response.write('{"data":[{"id":"not-allowed"}]}');
        await req.response.close();
      }
    });
    final c = ModelChannel(
        id: 'pc',
        name: 'pc',
        kind: 'workstation',
        model: 'qa',
        baseUrl: 'http://127.0.0.1:${server.port}/v1',
        apiKey: '');
    await expectLater(ApiClient.listModels(c), throwsA(isA<ApiException>()));
    c.apiKey = 'synthetic';
    await expectLater(ApiClient.listModels(c), throwsA(isA<ApiException>()));
    expect(hits, 1);
    c.baseUrl = 'http://192.0.2.12/v1';
    await expectLater(ApiClient.listModels(c), throwsA(isA<ApiException>()));
  });
}
