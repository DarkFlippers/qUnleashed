// The hex editor's on-screen keypad. Its keys are the shared HexPadKey the
// key dictionaries' sheet is built from too, so a change made to the key for
// one pad is pinned here for the other: digits typed into the document, an
// action greyed until it can run, a mode key that shows when it is on.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/hex_input/hex_pad_key.dart';
import 'package:qunleashed/pages/archive/editor/hex/document.dart';
import 'package:qunleashed/pages/archive/editor/hex/keypad.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/theme/theme.dart';

Future<void> _pump(
  WidgetTester tester,
  HexDocument document, {
  VoidCallback? onClose,
}) => tester.pumpWidget(
  MaterialApp(
    localizationsDelegates: L10n.localizationsDelegates,
    supportedLocales: L10n.supportedLocales,
    theme: buildAppTheme(Brightness.dark, Colors.orange),
    home: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: HexKeypad(document: document, onClose: onClose ?? () {}),
      ),
    ),
  ),
);

Finder _digit(int value) => find.byWidgetPredicate(
  (widget) => widget is HexPadKey && widget.value == value,
);

/// The colour [tooltip]'s action icon is drawn in.
Color? _iconColor(WidgetTester tester, String tooltip) => tester
    .widget<Icon>(
      find.descendant(of: find.byTooltip(tooltip), matching: find.byType(Icon)),
    )
    .color;

/// The pad key whose tooltip is [tooltip].
HexPadKey _key(WidgetTester tester, String tooltip) => tester.widget<HexPadKey>(
  find.ancestor(of: find.byTooltip(tooltip), matching: find.byType(HexPadKey)),
);

QAppColors _colors(WidgetTester tester) =>
    tester.element(find.byType(HexKeypad)).appColors;

void main() {
  testWidgets('digits are typed into the document a nibble at a time', (
    tester,
  ) async {
    final document = HexDocument([0x00, 0x11]);
    await _pump(tester, document);

    expect(
      find.descendant(of: _digit(10), matching: find.text('A')),
      findsOneWidget,
    );
    await tester.tap(_digit(10));
    await tester.tap(_digit(11));
    await tester.pump();

    expect(document.bytes, [0xAB, 0x11]);
  });

  testWidgets('Undo is greyed until there is something to undo', (
    tester,
  ) async {
    final document = HexDocument([0x00]);
    await _pump(tester, document);
    expect(_iconColor(tester, 'Undo'), _colors(tester).textMuted);
    expect(_key(tester, 'Undo').onPressed, isNull);

    await tester.tap(_digit(15));
    await tester.pump();
    expect(document.bytes, [0xF0]);
    expect(_iconColor(tester, 'Undo'), _colors(tester).textSecondary);
    expect(_key(tester, 'Undo').onPressed, isNotNull);

    await tester.tap(find.byTooltip('Undo'));
    await tester.pump();
    expect(document.bytes, [0x00]);
  });

  testWidgets('the mode key switches to insert, and shows it is on', (
    tester,
  ) async {
    final document = HexDocument([0x00]);
    await _pump(tester, document);
    expect(document.mode, HexEditMode.overwrite);
    expect(_iconColor(tester, 'Overwrite mode'), _colors(tester).textSecondary);

    await tester.tap(find.byTooltip('Overwrite mode'));
    await tester.pump();
    expect(document.mode, HexEditMode.insert);
    expect(_iconColor(tester, 'Insert mode'), _colors(tester).onAccent);

    await tester.tap(find.byTooltip('Insert mode'));
    await tester.pump();
    expect(document.mode, HexEditMode.overwrite);
  });

  testWidgets('Close calls back', (tester) async {
    var closed = 0;
    await _pump(tester, HexDocument([0x00]), onClose: () => closed++);

    await tester.tap(find.byTooltip('Close'));
    expect(closed, 1);
  });
}
