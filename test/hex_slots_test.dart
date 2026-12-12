import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/hex_slots.dart';
import 'package:qunleashed/theme/theme.dart';

void main() {
  final theme = buildAppTheme(Brightness.dark, const Color(0xFFCC241D));
  final colors = theme.extension<QAppColors>()!;

  /// Every character of [span] set in the typed ink.
  bool typed(InlineSpan span) {
    var all = true;
    span.visitChildren((leaf) {
      if (leaf is TextSpan &&
          (leaf.text?.isNotEmpty ?? false) &&
          leaf.style?.color != colors.textPrimary) {
        all = false;
      }
      return true;
    });
    return all;
  }

  Future<void> slots(WidgetTester tester, String digits, {int bytes = 4}) =>
      tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: HexSlots(digits: digits, bytes: bytes),
          ),
        ),
      );

  /// Each slot's text, and whether it is all typed.
  List<(String, bool)> shown(WidgetTester tester) => [
    for (final rich in tester.widgetList<RichText>(
      find.descendant(
        of: find.byType(HexSlots),
        matching: find.byType(RichText),
      ),
    ))
      (rich.text.toPlainText(), typed(rich.text)),
  ];

  testWidgets('fills a slot per byte, the rest left to type', (tester) async {
    await slots(tester, '04a1b');

    expect(shown(tester), [
      ('04', true),
      ('A1', true),
      ('B_', false),
      ('__', false),
    ]);
    expect(find.bySemanticsLabel('04 A1 B'), findsOneWidget);
  });

  testWidgets('ignores digits past its bytes', (tester) async {
    await slots(tester, '04A1B2C3D4', bytes: 4);

    expect(shown(tester).map((s) => s.$1), ['04', 'A1', 'B2', 'C3']);
    expect(find.bySemanticsLabel('04 A1 B2 C3'), findsOneWidget);
  });

  testWidgets('empty, shows every slot open', (tester) async {
    await slots(tester, '', bytes: 7);

    expect(shown(tester), List.filled(7, ('__', false)));
  });
}
