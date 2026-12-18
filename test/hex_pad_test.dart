// The hex pad the key dictionaries and Classic for registration type on. What
// is pinned here is what makes its keys big enough to hit on a phone - four
// rows of four digits beside a column of actions while it is narrow, two rows
// of ten once ten fit at full size - and that a held backspace goes on
// deleting, as a phone keyboard's does.
import 'dart:async';

import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/hex_input/hex_input_controller.dart';
import 'package:qunleashed/components/hex_input/hex_pad.dart';
import 'package:qunleashed/components/hex_input/hex_pad_key.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/theme/theme.dart';

import 'hex_input_helpers.dart';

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

const _digit = hexPadKey;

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

  testWidgets('a held backspace stops when the hold is cancelled', (
    tester,
  ) async {
    final controller = await _pump(tester, 320);
    for (var i = 0; i < 9; i++) {
      await tester.tap(_digit(0xA));
    }
    await tester.pump();

    final hold = await tester.startGesture(
      tester.getCenter(find.byTooltip(_backspace)),
    );
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 10));
    expect(controller.cells.filled, 8);
    await hold.cancel();
    await tester.pump(HexPadKey.repeatEvery * 3);
    expect(controller.cells.filled, 8);
  });

  testWidgets('a key turned off mid-hold stops repeating, and stays stopped '
      'once it is back on', (tester) async {
    var presses = 0;
    var enabled = true;
    late StateSetter setEnabled;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, Colors.orange),
        home: Scaffold(
          body: Center(
            child: StatefulBuilder(
              builder: (context, setState) {
                setEnabled = setState;
                return SizedBox(
                  width: 60,
                  child: HexPadKey.action(
                    icon: Icons.backspace_outlined,
                    tooltip: _backspace,
                    repeats: true,
                    onPressed: enabled ? () => presses++ : null,
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );

    final hold = await tester.startGesture(
      tester.getCenter(find.byType(HexPadKey)),
    );
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 10));
    expect(presses, 1);
    setEnabled(() => enabled = false);
    await tester.pump();
    setEnabled(() => enabled = true);
    await tester.pump(HexPadKey.repeatEvery * 3);
    expect(presses, 1, reason: 'no finger on it as far as it knows');
    await hold.up();
  });

  testWidgets('a paste gives way to a resize made while it read the '
      'clipboard, and a resize drops what a paste said', (tester) async {
    final controller = await _pump(tester, 320);
    final answer = Completer<Object?>();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) {
      return switch (call.method) {
        'Clipboard.getData' => answer.future,
        _ => Future.value(),
      };
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    controller.paste();
    await tester.pump();
    controller.resize(14);
    answer.complete({'text': '04A1B2C3D4E5'});
    await tester.pump();
    expect(controller.cells.filled, 0, reason: 'the paste was for 12');
    expect(controller.pasteMiss, isNull);

    fakeClipboard(tester, 'not hex');
    controller.paste();
    await tester.pump();
    expect(controller.pasteMiss, HexPasteMiss.noValue);
    controller.resize(8);
    expect(controller.pasteMiss, isNull, reason: 'it was about 14 digits');
  });

  testWidgets('a fill is an edit: a paste reading the clipboard gives way to '
      'it, and it drops what a paste said', (tester) async {
    final controller = await _pump(tester, 320);
    var answer = Completer<Object?>();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) {
      return switch (call.method) {
        'Clipboard.getData' => answer.future,
        _ => Future.value(),
      };
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    controller.paste();
    await tester.pump();
    controller.fill('0411223344FF');
    answer.complete({'text': '04A1B2C3D4E5'});
    await tester.pump();
    expect(controller.value, '0411223344FF', reason: 'the fill is newer');

    // A refused fill is no edit: it changes nothing, and a paste reading the
    // clipboard still lands.
    answer = Completer<Object?>();
    controller.paste();
    await tester.pump();
    var heard = 0;
    controller.addListener(() => heard++);
    expect(() => controller.fill('04A1'), throwsArgumentError);
    expect(heard, 0);
    answer.complete({'text': 'FFEEDDCCBBAA'});
    await tester.pump();
    expect(controller.value, 'FFEEDDCCBBAA');

    fakeClipboard(tester, 'not hex');
    controller.paste();
    await tester.pump();
    expect(controller.pasteMiss, HexPasteMiss.noValue);
    controller.fill('04A1B2C3D4E5');
    expect(controller.pasteMiss, isNull);
    expect(controller.cells.cursor, 12, reason: 'past the last');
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
