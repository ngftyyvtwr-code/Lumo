import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/pages/checkpoints_page.dart';
import 'package:pocket_agent/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _CheckpointHost extends StatefulWidget {
  final AppStore store;
  final ChatSession session;

  const _CheckpointHost({required this.store, required this.session});

  @override
  State<_CheckpointHost> createState() => _CheckpointHostState();
}

class _CheckpointHostState extends State<_CheckpointHost> {
  ChatSession? _restored;

  Future<void> _open() async {
    final restored = await Navigator.of(context).push<ChatSession>(
      MaterialPageRoute(
        builder: (_) => CheckpointsPage(
          store: widget.store,
          session: widget.session,
        ),
      ),
    );
    if (mounted) setState(() => _restored = restored);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_restored == null ? 'no-restore' : 'restored'),
              TextButton(onPressed: _open, child: const Text('打开检查点')),
            ],
          ),
        ),
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      '017 replay is read-only and restore creates an independent branch',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(430, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    final store = AppStore();
    await store.load();
    final session = ChatSession(
      id: 'qa-checkpoint',
      title: 'Synthetic checkpoint',
      messages: [
        ChatMessage(id: 'q1', role: 'user', content: 'synthetic question'),
        ChatMessage(id: 'a1', role: 'assistant', content: 'synthetic reply'),
      ],
    );
    store.sessions.add(session);
    final sessionsBeforeRestore = store.sessions.length;
    await tester.pumpWidget(
      MaterialApp(home: _CheckpointHost(store: store, session: session)),
    );
    await tester.tap(find.text('打开检查点'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('创建检查点'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'before-restore');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(store.checkpointsForSession(session.id), hasLength(1));

    await tester.tap(find.text('before-restore'));
    await tester.pumpAndSettle();
    expect(find.textContaining('synthetic question'), findsOneWidget);
    expect(find.textContaining('synthetic reply'), findsOneWidget);
    expect(session.messages, hasLength(2));
    await tester.tap(find.text('恢复此版本为新分支'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(store.sessions, hasLength(sessionsBeforeRestore));
    await tester.tap(find.text('before-restore'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('恢复此版本为新分支'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('创建恢复分支'));
    await tester.pumpAndSettle();
    expect(find.text('restored'), findsOneWidget);
    expect(store.sessions, hasLength(sessionsBeforeRestore + 1));
    final branch =
        store.sessions.singleWhere((item) => item.title.contains('恢复版'));
    expect(branch.messages.map((e) => e.content), [
      'synthetic question',
      'synthetic reply',
    ]);
    expect(session.messages, hasLength(2));
    final reopened = AppStore();
    await reopened.load();
    expect(reopened.currentSessionId, branch.id);
    expect(reopened.sessionById(branch.id)?.messages, hasLength(2));
    expect(reopened.sessionById(session.id)?.messages, hasLength(2));
    expect(reopened.checkpointsForSession(session.id), hasLength(1));
  });
}
