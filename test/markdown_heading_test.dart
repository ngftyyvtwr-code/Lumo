import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/widgets/markdown_text.dart';

Future<void> render(WidgetTester tester, String text) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(body: MarkdownText(text)),
  ));
}
void main() {
  testWidgets('hash-prefixed literal words remain visible', (tester) async {
    await render(tester, '#FF0000');
    expect(find.text('#FF0000', findRichText: true), findsOneWidget);
  });
  testWidgets('hashtag remains visible', (tester) async {
    await render(tester, '#design');
    expect(find.text('#design', findRichText: true), findsOneWidget);
  });
  testWidgets('standard ATX headings still display title', (tester) async {
    await render(tester, '## Actual heading');
    expect(find.text('Actual heading'), findsOneWidget);
  });
  testWidgets('seven hash signs stay plain text', (tester) async {
    await render(tester, '####### Reference');
    expect(find.text('####### Reference', findRichText: true), findsOneWidget);
  });
}
