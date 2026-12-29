import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/widgets/approval_sheet.dart';

final _syntheticCall = ToolCallInfo(
  id: 'synthetic-call',
  name: 'synthetic_tool',
  arguments: '{"target":"synthetic"}',
);

void _setViewport(WidgetTester tester, {Size size = const Size(800, 1000)}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<String?> _choose(WidgetTester tester, String choiceLabel) async {
  _setViewport(tester);
  String? result;
  await tester.pumpWidget(MaterialApp(
    home: Builder(builder: (context) {
      return Scaffold(
        body: TextButton(
          onPressed: () async {
            result = await showModalBottomSheet<String>(
              context: context,
              builder: (_) => ApprovalSheet(call: _syntheticCall),
            );
          },
          child: const Text('open approval'),
        ),
      );
    }),
  ));

  await tester.tap(find.text('open approval'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(choiceLabel));
  await tester.pumpAndSettle();
  return result;
}

void main() {
  testWidgets('shows the synthetic tool request and all explicit choices',
      (tester) async {
    _setViewport(tester);
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (context) {
        return Scaffold(
          body: TextButton(
            onPressed: () => showModalBottomSheet<String>(
              context: context,
              builder: (_) => ApprovalSheet(call: _syntheticCall),
            ),
            child: const Text('open approval'),
          ),
        );
      }),
    ));

    await tester.tap(find.text('open approval'));
    await tester.pumpAndSettle();

    expect(find.text('需要你的确认'), findsOneWidget);
    expect(find.text('synthetic_tool'), findsOneWidget);
    expect(find.textContaining('"target": "synthetic"'), findsOneWidget);
    expect(find.text('拒绝'), findsOneWidget);
    expect(find.text('允许一次'), findsOneWidget);
    expect(find.text('以后同类工具都允许'), findsOneWidget);
  });

  testWidgets('reject choice returns deny without invoking an action',
      (tester) async {
    expect(await _choose(tester, '拒绝'), 'deny');
  });

  testWidgets('one-time approval returns allow', (tester) async {
    expect(await _choose(tester, '允许一次'), 'allow');
  });

  testWidgets('persistent choice is returned only after explicit selection',
      (tester) async {
    expect(await _choose(tester, '以后同类工具都允许'), 'always');
  });

  testWidgets('barrier dismissal returns null rather than an approval',
      (tester) async {
    _setViewport(tester);
    String? result = 'pending';
    var completed = false;
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (context) {
        return Scaffold(
          body: TextButton(
            onPressed: () async {
              result = await showModalBottomSheet<String>(
                context: context,
                builder: (_) => ApprovalSheet(call: _syntheticCall),
              );
              completed = true;
            },
            child: const Text('open approval'),
          ),
        );
      }),
    ));

    await tester.tap(find.text('open approval'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(400, 100));
    await tester.pumpAndSettle();

    expect(completed, isTrue);
    expect(result, isNull);
  });

  testWidgets('short viewport scrolls to the approval buttons without overflow',
      (tester) async {
    _setViewport(tester, size: const Size(800, 600));
    String? result;
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (context) {
        return Scaffold(
          body: TextButton(
            onPressed: () async {
              result = await showModalBottomSheet<String>(
                context: context,
                builder: (_) => ApprovalSheet(call: _syntheticCall),
              );
            },
            child: const Text('open approval'),
          ),
        );
      }),
    ));

    await tester.tap(find.text('open approval'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final allowOnce = find.text('允许一次');
    await tester.ensureVisible(allowOnce);
    await tester.pumpAndSettle();
    await tester.tap(allowOnce);
    await tester.pumpAndSettle();

    expect(result, 'allow');
    expect(tester.takeException(), isNull);
  });
}
