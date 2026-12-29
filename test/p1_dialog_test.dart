import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/pages/horizon_page.dart';
import 'package:pocket_agent/pages/workshop_page.dart';
import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
      '019 background saves focused input once and reopening is read-only',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    final store = AppStore();
    await store.load();
    final app = store.createPocketApp('notes')!;
    store.addPocketComponent(app.id, 'input');
    final id = app.components.last.id;
    var changes = 0;
    store.addListener(() => changes++);
    await t.pumpWidget(
        MaterialApp(home: PocketAppPreviewPage(store: store, appId: app.id)));
    await t.enterText(find.byType(TextField), '未失焦的草稿');
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(app.state[id], '未失焦的草稿');
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpWidget(const SizedBox());
    expect(changes, 1);
    final reopened = AppStore();
    await reopened.load();
    reopened.addListener(() => changes++);
    await t.pumpWidget(MaterialApp(
        home: PocketAppPreviewPage(store: reopened, appId: app.id)));
    expect(find.text('未失焦的草稿'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    expect(changes, 1);
  });

  for (final save in [false, true]) {
    testWidgets('019 and 020 editor transitions save=$save', (t) async {
      SharedPreferences.setMockInitialValues({});
      final s = AppStore();
      await s.load();
      final plan = s.createTaskPlan(title: 'QA', nextStep: 'initial')!;
      final a = s.createPocketApp('initial')!;
      Future<void> show(Widget w) async {
        await t.pumpWidget(MaterialApp(home: w));
        await t.pumpAndSettle();
      }

      Future<void> tap(Finder f) async {
        await t.tap(f);
        await t.pumpAndSettle();
      }

      Future<void> edit() async {
        await t.enterText(find.byType(TextField).first, 'edited');
        await tap(find.text(save ? '保存' : '取消'));
        expect(find.byType(AlertDialog), findsNothing);
      }

      await show(HorizonPage(store: s, currentSession: ChatSession(id: 'qa')));
      await tap(find.byTooltip('计划操作'));
      await tap(find.text('更新下一步'));
      await edit();
      expect(plan.nextStep, save ? 'edited' : 'initial');
      await show(PocketWorkshopPage(store: s));
      await tap(find.byType(PopupMenuButton<String>).first);
      await tap(find.text('编辑名称'));
      await edit();
      expect(a.name, save ? 'edited' : 'initial');
      final label = a.components.first.label;
      await show(PocketAppEditorPage(store: s, appId: a.id));
      await tap(find.byType(ListTile).first);
      await edit();
      expect(a.components.first.label, save ? 'edited' : label);
    });
  }
}
