import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/p2_lens.dart';

void main() {
  test('030 requires per-image camera and model sharing consent', () async {
    final channel = ModelChannel(
      id: 'qa',
      name: 'QA',
      kind: 'custom',
      model: 'vision-qa',
      baseUrl: 'http://127.0.0.1:1234/v1',
      apiKey: 'synthetic',
    );
    await expectLater(
      P2LensAnalyzer.analyze(
        channel: channel,
        profile: const LensProfile(),
        consent: const LensConsent(
            cameraGranted: true, shareThisImageWithModel: false),
        imageBytes: const [1, 2, 3],
        mimeType: 'image/jpeg',
        question: 'describe',
      ),
      throwsStateError,
    );
  });

  test('030 sends one approved image and no conversation history', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    Map<String, dynamic>? request;
    server.listen((req) async {
      final bytes = await req.fold<List<int>>(
        <int>[],
        (buffer, chunk) => buffer..addAll(chunk),
      );
      request = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      req.response.headers.contentType = ContentType('text', 'event-stream');
      req.response.write(
          'data: {"choices":[{"delta":{"content":"visible scene"}}]}\n\n');
      req.response.write('data: [DONE]\n\n');
      await req.response.close();
    });
    final channel = ModelChannel(
      id: 'qa',
      name: 'QA',
      kind: 'custom',
      model: 'vision-qa',
      baseUrl: 'http://127.0.0.1:${server.port}/v1',
      apiKey: 'synthetic',
    );
    final answer = await P2LensAnalyzer.analyze(
      channel: channel,
      profile: const LensProfile(avatarName: 'Mira', responseStyle: 'brief'),
      consent:
          const LensConsent(cameraGranted: true, shareThisImageWithModel: true),
      imageBytes: const [1, 2, 3, 4],
      mimeType: 'image/jpeg',
      question: 'What is visible?',
    );
    expect(answer, 'visible scene');
    final messages = request!['messages'] as List;
    expect(messages, hasLength(2));
    expect(jsonEncode(messages), isNot(contains('old conversation')));
    expect(jsonEncode(messages), contains('data:image/jpeg;base64,AQIDBA=='));
    expect(request!.containsKey('tools'), isFalse);
    expect(request!['max_tokens'], 512);
  });
}
