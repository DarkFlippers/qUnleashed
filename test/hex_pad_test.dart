// The hex pad the key dictionaries and Classic for registration type on. What
// is pinned here is what makes its keys big enough to hit on a phone - four
// rows of four digits beside a column of actions while it is narrow, two rows
// of ten once ten fit at full size - and that a held backspace goes on
// deleting, as a phone keyboard's does.
import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/hex_input/hex_input_controller.dart';
import 'package:qunleashed/components/hex_input/hex_pad.dart';
import 'package:qunleashed/components/hex_input/hex_pad_key.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/theme/theme.dart';

Future<HexInputController> _pump(WidgetTester tester, double width) async {
  final controller = HexInputController(12, area: '[Test]');
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      theme: buildAppTheme(Brightness.dark, Colors.orange),
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: width,
            child: HexPad(controller: controller),
          ),
        ),
      ),
    ),
  );
  return controller;
}

Finder _digit(int value) => find.byWidgetPredicate(
  (widget) => widget is HexPadKey && widget.value == value,
);

const _backspace = 'Clear the digit before';

void main() {
  testWidgets('narrow, it is four rows of four digits in order and a column '
      'of actions, every key at least 48 dp each way', (tester) async {
    // A 360 dp phone's sheet, its 20 dp margins off.
    await _pump(tester, 320);

    for (var row = 0; row < 4; row++) {
      final first = tester.getRect(_digit(row * 4));
      for (var column = 1; column < 4; column++) {
        expect(
          tester.getRect(_digit(row * 4 + column)).top,
          first.top,
          reason: '${row * 4 + column} beside ${row * 4}',
        );
      }
      if (row > 0) {
        expect(
          first.left,
          tester.getRect(_digit(0)).left,
          reason: '${row * 4} under 0',
        );
      }
    }
    final keys = find.byType(HexPadKey);
    expect(keys, findsNWidgets(20));
    for (final key in keys.evaluate()) {
      final size = tester.getSize(find.byWidget(key.widget));
      expect(size.width, greaterThanOrEqualTo(48));
      expect(size.height, greaterThanOrEqualTo(48));
    }
    final actions = [
      for (final tooltip in [_backspace, 'Previous digit', 'Next digit'])
        tester.getRect(find.byTooltip(tooltip)),
      tester.getRect(find.byTooltip('Paste')),
    ];
    for (final action in actions) {
      expect(action.left, greaterThan(tester.getRect(_digit(3)).right));
    }
  });

  testWidgets('wide, it is two rows of ten, the actions at their ends', (
    tester,
  ) async {
    await _pump(tester, HexPad.wideFrom);

    expect(tester.getRect(_digit(7)).top, tester.getRect(_digit(0)).top);
    expect(tester.getRect(_digit(8)).top, tester.getRect(_digit(15)).top);
    expect(
      tester.getRect(find.byTooltip(_backspace)).top,
      tester.getRect(_digit(0)).top,
    );
    expect(
      tester.getRect(find.byTooltip(_backspace)).left,
      greaterThan(tester.getRect(_digit(7)).right),
    );
    expect(tester.getSize(_digit(0)).width, greaterThanOrEqualTo(48));
  });

  testWidgets('a held backspace goes on deleting until it is let go', (
    tester,
  ) async {
    final controller = await _pump(tester, 320);
    for (final value in [0xA, 0, 0xA, 1, 0xA, 2, 0xA, 3, 0xA]) {
      await tester.tap(_digit(value));
    }
    await tester.pump();
    expect(controller.cells.filled, 9);

    await tester.tap(find.byTooltip(_backspace));
    await tester.pump();
    expect(controller.cells.filled, 8, reason: 'a tap is one');

    final hold = await tester.startGesture(
      tester.getCenter(find.byTooltip(_backspace)),
    );
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 10));
    expect(controller.cells.filled, 7, reason: 'one as the hold begins');
    await tester.pump(HexPadKey.repeatEvery * 3);
    expect(controller.cells.filled, 4, reason: 'then one each beat');
    await hold.up();
    await tester.pump(HexPadKey.repeatEvery * 3);
    expect(controller.cells.filled, 4, reason: 'none once let go');
  });

  testWidgets('a digit is raised above the pad, an action only outlined', (
    tester,
  ) async {
    await _pump(tester, 320);
    final colors = tester.element(find.byType(HexPad)).appColors;
    Material surface(Finder key) => tester.widget<Material>(
      find.descendant(of: key, matching: find.byType(Material)).first,
    );

    final digit = surface(_digit(0));
    expect(digit.color, raisedOn(colors));
    expect(digit.color, isNot(colors.card));
    final action = surface(find.byTooltip('Paste'));
    expect(action.color, Colors.transparent);
    expect(
      (action.shape! as RoundedRectangleBorder).side.color,
      colors.divider,
    );
  });
}
