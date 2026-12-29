import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('AppStore.load preserves valid sessions and settings beside bad entries',
      () async {
    SharedPreferences.setMockInitialValues({
      'pocket_agent_state_v1': jsonEncode({
        'sessions': [
          {
            'id': 'synthetic-valid-session',
            'title': 'Synthetic title',
            'messages': [
              {'id': 'good-message', 'role': 'user', 'content': 'kept'},
              {
                'id': 'recoverable-message',
                'role': 7,
                'content': 'also kept',
                'images': 'bad list shape',
              },
            ],
          },
          42,
          {'id': 'synthetic-second-session', 'messages': 'bad list shape'},
        ],
        'channels': <Object?>[],
        'currentSessionId': 'synthetic-valid-session',
        'themeMode': 'dark',
        'fontScale': 1.25,
        'skillsSeeded': true,
        'skills': <Object?>[],
        'memories': <Object?>[],
      }),
    });

    final store = AppStore();
    addTearDown(store.dispose);
    await store.load();

    expect(store.loaded, isTrue);
    expect(store.themeMode, 'dark');
    expect(store.fontScale, 1.25);
    expect(store.currentSessionId, 'synthetic-valid-session');
    expect(store.sessions, hasLength(2));
    expect(store.sessions.first.messages, hasLength(2));
    expect(store.sessions.first.messages.last.content, 'also kept');
    expect(store.sessions.first.messages.last.role, 'assistant');
    expect(store.sessions.last.id, 'synthetic-second-session');
    expect(store.sessions.last.messages, isEmpty);
  });
}
