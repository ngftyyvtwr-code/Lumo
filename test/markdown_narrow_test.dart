import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/widgets/markdown_text.dart';

Future<void> render(WidgetTester tester, String text, double scale,
    {double width = 240}) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(body: Center(
      child: SizedBox(width: width, height: 500,
        child: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(scale)),
          child: SingleChildScrollView(child: MarkdownText(text)),
        ),
      ),
    )),
  ));
}
void expectSingleLineLabel(WidgetTester tester, String label) {
  final rich = find.descendant(of: find.text(label), matching: find.byType(RichText));
  expect(rich, findsOneWidget);
  final paragraph = tester.renderObject<RenderParagraph>(rich);
  final boxes = paragraph.getBoxesForSelection(
    TextSelection(baseOffset: 0, extentOffset: label.length));
  expect(boxes, isNotEmpty);
  expect(boxes.map((box) => box.top).toSet().length, 1);
}
void main() {
  testWidgets('two digit label stays one line at 2x text scale', (tester) async {
    await render(tester, '12. Readable text', 2);
    expectSingleLineLabel(tester, '12');
    expect(tester.takeException(), isNull);
  });
  testWidgets('three digit label stays one line at 2x text scale', (tester) async {
    await render(tester, '123. Readable text', 2);
    expectSingleLineLabel(tester, '123');
    expect(tester.takeException(), isNull);
  });
  testWidgets('short label remains readable at normal scale', (tester) async {
    await render(tester, '1. Normal item', 1);
    expectSingleLineLabel(tester, '1');
    expect(tester.takeException(), isNull);
  });
  testWidgets('long numbered item fits narrow container', (tester) async {
    await render(tester, '12345678901234567890. Some longer content', 2, width: 180);
    expect(tester.takeException(), isNull);
    expect(find.text('Some longer content', findRichText: true), findsOneWidget);
    final content = tester.getSize(find.text('Some longer content', findRichText: true));
    expect(content.width, greaterThanOrEqualTo(90));
  });
}
