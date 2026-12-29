import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/pages/chat_page.dart';
import 'package:pocket_agent/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _phoneChannel = MethodChannel('pocket_agent/accessibility');

Future<AppStore> _store() async {
  SharedPreferences.setMockInitialValues({});
  final store = AppStore();
  await store.load();
  store.onboardingDone = true;
  store.askPermissionsOnLaunch = false;
  return store;
}

Future<void> _show(
  WidgetTester tester,
  AppStore store,
  ChatSession session,
) async {
  await tester.pumpWidget(
    MaterialApp(home: ChatPage(store: store, session: session)),
  );
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_phoneChannel, null);
  });

  testWidgets(
      '018 unavailable system recognizer does not request mic or record',
      (tester) async {
    var permissionRequests = 0;
    var recognitions = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_phoneChannel, (call) async {
      if (call.method == 'hasSpeechActivity') return false;
      if (call.method == 'requestMicPermission') permissionRequests++;
      if (call.method == 'recognizeSpeech') recognitions++;
      return null;
    });
    final store = await _store();
    final session = ChatSession(id: 'voice_qa');
    await _show(tester, store, session);
    await tester.tap(find.byTooltip('语音输入'));
    await tester.pumpAndSettle();
    expect(find.textContaining('无法打开系统语音识别界面'), findsOneWidget);
    expect(permissionRequests, 0);
    expect(recognitions, 0);
    expect(session.messages, isEmpty);
  });

  testWidgets('018 consent cancellation does not request mic or recognize',
      (tester) async {
    var permissionRequests = 0;
    var recognitions = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_phoneChannel, (call) async {
      if (call.method == 'hasSpeechActivity') return true;
      if (call.method == 'requestMicPermission') permissionRequests++;
      if (call.method == 'recognizeSpeech') recognitions++;
      return null;
    });
    final store = await _store();
    final session = ChatSession(id: 'voice_qa');
    await _show(tester, store, session);
    await tester.tap(find.byTooltip('语音输入'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(permissionRequests, 0);
    expect(recognitions, 0);
    expect(session.messages, isEmpty);
  });

  testWidgets('018 recognized speech becomes an unsent draft only',
      (tester) async {
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_phoneChannel, (call) async {
      calls.add(call.method);
      if (call.method == 'hasSpeechActivity') return true;
      if (call.method == 'requestMicPermission') {
        return {'supported': true, 'microphone': true};
      }
      if (call.method == 'recognizeSpeech') {
        return {'status': 'ok', 'text': 'synthetic voice draft'};
      }
      return null;
    });
    final store = await _store();
    final session = ChatSession(id: 'voice_qa');
    await _show(tester, store, session);
    await tester.tap(find.byTooltip('语音输入'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('继续'));
    await tester.pumpAndSettle();
    final draft =
        tester.widget<EditableText>(find.byType(EditableText)).controller.text;
    expect(draft, 'synthetic voice draft');
    expect(calls, contains('requestMicPermission'));
    expect(calls, contains('recognizeSpeech'));
    expect(session.messages, isEmpty);
  });

  testWidgets('018 unavailable service returns focus and keeps draft',
      (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_phoneChannel, (call) async {
      if (call.method == 'hasSpeechActivity') return true;
      if (call.method == 'requestMicPermission')
        return {'supported': true, 'microphone': true};
      if (call.method == 'recognizeSpeech')
        return {'status': 'unavailable', 'error': '系统语音服务未响应'};
      return null;
    });
    final store = await _store();
    final session = ChatSession(id: 'qa');
    await _show(tester, store, session);
    await tester.enterText(find.byType(EditableText), 'existing');
    await tester.tap(find.byTooltip('语音输入'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('继续'));
    await tester.pumpAndSettle();
    final editor = tester.widget<EditableText>(find.byType(EditableText));
    expect(editor.controller.text, 'existing');
    expect(editor.focusNode.hasFocus, isTrue);
    expect(find.textContaining('可用输入法语音'), findsOneWidget);
    expect(session.messages, isEmpty);
  });
}
