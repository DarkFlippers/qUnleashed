// The hex editor's on-screen keypad. Its keys are the HexPadKey that HexPad
// is built from too, so a change made to the key for that pad is pinned here
// for this one: digits typed into the document, an action greyed until it can
// run, a mode key that shows when it is on.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/hex_input/hex_pad_key.dart';
import 'package:qunleashed/components/screen_recording.dart';
import 'package:qunleashed/pages/archive/editor/hex/document.dart';
import 'package:qunleashed/pages/archive/editor/hex/editor.dart';
import 'package:qunleashed/pages/archive/editor/hex/find.dart';
import 'package:qunleashed/pages/archive/editor/hex/keypad.dart';
import 'package:qunleashed/pages/archive/editor/hex/style.dart';
import 'package:qunleashed/pages/archive/editor/hex/view.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/theme/theme.dart';

import 'hex_input_helpers.dart';
import 'view_size.dart';

Future<void> _pump(
  WidgetTester tester,
  HexDocument document, {
  VoidCallback? onClose,
  bool recording = false,
}) => tester.pumpWidget(
  MaterialApp(
    builder: (_, child) => ScreenRecording(on: recording, child: child!),
    localizationsDelegates: L10n.localizationsDelegates,
    supportedLocales: L10n.supportedLocales,
    theme: buildAppTheme(Brightness.dark, Colors.orange),
    home: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: HexKeypad(
          document: document,
          digitFocus: FocusNode(),
          onClose: onClose ?? () {},
        ),
      ),
    ),
  ),
);

const _digit = hexPadKey;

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

  // The touches are in the recording too, and the pad's keys do not move.
  testWidgets('while the screen is recorded, digits come from the phone\'s '
      'keyboard', (tester) async {
    final document = HexDocument([0x00, 0x11, 0x22]);
    await _pump(tester, document, recording: true);

    for (var value = 0; value < 16; value++) {
      expect(_digit(value), findsNothing);
    }
    final field = find.byType(TextField);
    await tester.enterText(field, 'a');
    await tester.enterText(field, 'B');
    // Pasted, with something that is no digit in it.
    await tester.enterText(field, 'c:D');
    await tester.pump();

    expect(document.bytes, [0xAB, 0xCD, 0x22]);
    expect(find.text('c:D'), findsNothing, reason: 'the field keeps nothing');

    await tester.tap(find.byTooltip('Left'));
    await tester.enterText(field, '7');
    expect(document.bytes, [0xAB, 0xC7, 0x22]);
  });

  Future<HexDocument> pumpEditor(WidgetTester tester, Size size) async {
    final document = HexDocument([0x00, 0x11, 0x22]);
    final search = HexFindController(document);
    addTearDown(search.dispose);
    sizeView(tester, size);
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) => ScreenRecording(on: true, child: child!),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        theme: buildAppTheme(Brightness.dark, Colors.orange),
        home: Scaffold(
          body: HexEditor(document: document, find: search),
        ),
      ),
    );
    addTearDown(() => tester.pumpWidget(const SizedBox()));
    return document;
  }

  Future<void> tapByte(
    WidgetTester tester,
    HexDocument document,
    int at,
  ) async {
    final metrics = HexMetrics(
      charWidth: hexCharWidth(),
      bytesPerRow: tester.widget<HexTable>(find.byType(HexTable)).bytesPerRow,
      offsetDigits: hexOffsetDigits(document.length),
    );
    await tester.tapAt(
      tester.getTopLeft(find.byType(HexTable)) +
          Offset(
            metrics.hexCellLeft(at) + metrics.byteWidth / 2,
            kHexHeaderHeight + kHexRowHeight / 2,
          ),
    );
    // Past the wait for a second tap.
    await tester.pump(const Duration(milliseconds: 400));
    expect(document.cursor, at);
  }

  // `enterText` would ask for the keyboard itself, so this goes by the
  // connection each tap has left open.
  testWidgets('and into the byte tapped, before the keypad is opened and '
      'after', (tester) async {
    final document = await pumpEditor(tester, const Size(400, 800));

    await tapByte(tester, document, 1);
    await tester.tap(find.byTooltip('Hex keypad'));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isTrue);
    tester.testTextInput.enterText('E');
    await tester.pump();

    await tapByte(tester, document, 2);
    expect(tester.testTextInput.isVisible, isTrue);
    tester.testTextInput.enterText('F');
    await tester.pump();

    expect(document.bytes, [0x00, 0xE1, 0xF2]);
  });

  testWidgets('and leaves room for the bytes above it on a phone held '
      'sideways', (tester) async {
    final document = await pumpEditor(tester, const Size(844, 322));
    await tester.tap(find.byTooltip('Hex keypad'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Undo'), findsWidgets);

    // What an iPhone has left once its keyboard is up. An overflow fails the
    // test, and a keyboard that closes again would do so on every tap.
    sizeView(tester, const Size(844, 150));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isTrue);
    expect(
      tester.getSize(find.byType(HexTable)).height,
      greaterThan(kHexHeaderHeight + kHexRowHeight),
    );
    tester.testTextInput.enterText('A');
    await tester.pump();
    expect(document.bytes, [0xA0, 0x11, 0x22]);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(HexKeypad), findsNothing);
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
