import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/widgets/markdown_text.dart';

Future<void> render(WidgetTester tester, String text, double scale) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(body: MediaQuery(
      data: MediaQueryData(textScaler: TextScaler.linear(scale)),
      child: MarkdownText(text),
    )),
  ));
}
RichText displayed(WidgetTester tester, String text) {
  final finder = find.byWidgetPredicate(
    (widget) => widget is RichText && widget.text.toPlainText() == text,
  );
  expect(finder, findsOneWidget);
  return tester.widget<RichText>(finder);
}
void main() {
  for (final item in <String, String>{
    'Plain paragraph': 'Plain paragraph',
    '- Bullet example': 'Bullet example',
    '1. Numbered example': 'Numbered example',
    '> Quoted example': 'Quoted example',
    'Some **bold** words': 'Some bold words',
  }.entries) {
    testWidgets('honours text scaling: ${item.key}', (tester) async {
      await render(tester, item.key, 2.0);
      expect(displayed(tester, item.value).textScaler.scale(10), 20);
    });
  }
  testWidgets('default scaling unchanged', (tester) async {
    await render(tester, 'Normal text', 1.0);
    expect(displayed(tester, 'Normal text').textScaler.scale(10), 10);
  });
  testWidgets('standard heading continues to use text scaling', (tester) async {
    await render(tester, '## Sample heading', 2.0);
    expect(displayed(tester, 'Sample heading').textScaler.scale(10), 20);
  });
}
