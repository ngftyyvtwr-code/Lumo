import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/error_display.dart';

void main() {
  test('shortText preserves UTF-16 surrogate pairs at cutoff', () {
    final split = shortText('a' * 79 + '\u{1F600}b', 80);
    expect(split, 'a' * 79 + '\u2026');
    expect(shortText('a' * 78 + '\u{1F600}b', 80),
        'a' * 78 + '\u{1F600}\u2026');
    expect(shortText('\u{1F600}a', 1), '\u2026');
    expect(shortText('\u{1F600}', 2), '\u{1F600}');
  });

  test('shortText retains unchanged whitespace and truncation behaviour', () {
    expect(shortText('  a   b  ', 3), 'a b');
    expect(shortText('abc', 0), '\u2026');
    expect(shortText('abc', 3), 'abc');
    expect(shortText('abcd', 3), 'abc\u2026');
  });
}
