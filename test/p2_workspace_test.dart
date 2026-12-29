import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/pages/chat_page.dart';
import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('021 phone workspace opens comparison with no default recipients',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    final s = AppStore();
    await s.load();
    s.onboardingDone = true;
    s.askPermissionsOnLaunch = false;
    for (final id in ['A', 'B']) {
      s.channels.add(ModelChannel(
          id: id,
          name: id,
          baseUrl: 'https://example.test',
          apiKey: 'synthetic',
          model: id));
    }
    await t.binding.setSurfaceSize(const Size(360, 780));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final session = ChatSession(id: 'qa');
    s.sessions.add(session);
    await t.pumpWidget(MaterialApp(home: ChatPage(store: s, session: session)));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('打开 AI 工作区'));
    await t.pumpAndSettle();
    await t.tap(find.text('多模型比较与协商'));
    await t.pumpAndSettle();
    expect(find.text('并行比较（0）'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'question');
    await t.tap(find.text('A · A'));
    await t.pumpAndSettle();
    expect(t.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
    await t.tap(find.text('B · B'));
    await t.pumpAndSettle();
    expect(
        t.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNotNull);
    expect(find.textContaining('synthetic'), findsNothing);
  });
}
