import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/pages/chat_page.dart';
import 'package:pocket_agent/pages/skills_page.dart';
import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/store.dart';
import 'package:pocket_agent/skills.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late AppStore s;
  Future<void> init() async {
    SharedPreferences.setMockInitialValues({});
    s = AppStore();
    await s.load();
    s.onboardingDone = true;
    s.askPermissionsOnLaunch = false;
  }

  testWidgets('012 single composer on wide and narrow views', (t) async {
    await init();
    await t.binding.setSurfaceSize(const Size(1150, 850));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final session = ChatSession(id: 'sample');
    s.sessions.add(session);
    await t.pumpWidget(MaterialApp(home: ChatPage(store: s, session: session)));
    await t.pumpAndSettle();
    expect(find.text('AI 工作区'), findsOneWidget);
    expect(find.byType(EditableText), findsOneWidget);
    await t.binding.setSurfaceSize(const Size(380, 780));
    await t.pumpAndSettle();
    expect(find.byTooltip('打开 AI 工作区'), findsOneWidget);
    expect(find.byType(EditableText), findsOneWidget);
  });
  testWidgets('013 flow preview validate persist and render', (t) async {
    await init();
    await t.binding.setSurfaceSize(const Size(940, 1100));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(MaterialApp(home: SkillsPage(store: s)));
    await t.pumpAndSettle();
    await t.tap(find.text('可视化流程'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).first, 'qa-flow');
    await t.enterText(find.byType(TextField).at(1), 'QA');
    expect(find.textContaining('DSL 预览'), findsOneWidget);
    await t.tap(find.text('校验并保存'));
    await t.pumpAndSettle();
    await s.save();
    final r = AppStore();
    await r.load();
    final flow = r.findSkill('qa-flow')!;
    expect(renderSkillBatch(flow, {}).actions.length, 3);
    expect(renderSkillBatch(flow, {'app': 'qa.example'}).raw,
        contains('qa.example'));
  });
}
