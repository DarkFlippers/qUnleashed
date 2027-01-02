import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/fit_text.dart';
import 'package:qunleashed/pages/devices/widgets/cards/device_actions_row.dart';
import 'package:qunleashed/services/localization/gen/l10n_generated.dart';
import 'package:qunleashed/services/localization/l10n.dart' show l10n;

import 'pump_fresh.dart';

/// That an action button's label gets smaller rather than overflowing or losing
/// its end, once the buttons turn horizontal at 170 each - a row of 530. Why the label
/// is a loose `Flexible` is in `device_actions_row.dart`. #562.
///
/// Below 530 the buttons stack the icon over the label, and there a label is
/// drawn whole and the buttons grow taller than square when it needs more
/// room. #666.
///
/// The widths are the row's, not the phone's: the device page pads the row 14
/// on each side, so #666's 320 phone is a 292 row.
///
/// The test font draws every glyph as a square of the font size, and a line
/// is 1.43 of it, the theme's body text height. So "Play Alert" at 14 is 140
/// wide; with the 26 icon and the 10 gap that is 176, past a 170 button
/// already at a scale of 1, and 218 at 1.3. Every label here is therefore
/// wider than the real font would draw it, and wraps sooner.
void main() {
  /// How many lines [label] is drawn on.
  int lines(WidgetTester tester, String label) {
    final text = tester.renderObject<RenderParagraph>(find.text(label));
    return text
        .getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: label.length),
        )
        .map((box) => box.top)
        .toSet()
        .length;
  }

  /// How large [label] is drawn, 1 for as large as it was asked for.
  double scaleOf(WidgetTester tester, String label) => tester
      .renderObject<RenderFitText>(
        find.ancestor(of: find.text(label), matching: find.byType(FitText)),
      )
      .scale;

  final labels = [
    l10n.deviceActionRemote,
    l10n.deviceActionPlayAlert,
    l10n.deviceActionReboot,
  ];

  /// The button [label] is drawn in.
  Rect buttonOf(WidgetTester tester, String label) => tester.getRect(
    find.ancestor(of: find.text(label), matching: find.byType(InkWell)),
  );

  /// Builds the row [width] wide at [textScale], and returns what it threw.
  Future<Object?> render(
    WidgetTester tester,
    double width, {
    double textScale = 1,
    Locale? locale,
  }) async {
    await pumpFresh(
      tester,
      window: Size(width, 400),
      textScale: textScale,
      locale: locale,
      home: Scaffold(
        // A list, as on the device page: the row gets no height from its
        // parent, so the buttons' heights are their own.
        body: ListView(
          children: [
            DeviceActionsRow(
              onRemoteControl: () {},
              onPlayAlert: () {},
              onReboot: () {},
            ),
          ],
        ),
      ),
    );
    return tester.takeException();
  }

  // Right at the turn, where the buttons are narrowest, at a text scale of
  // 1.3: the width and scale the issue estimated German "Signal abspielen" at.
  testWidgets('a label too long for its button gets smaller', (tester) async {
    expect(await render(tester, 530, textScale: 1.3), isNull);

    const label = 'Play Alert';
    expect(scaleOf(tester, label), lessThan(1));
    expect(lines(tester, label), 1);
    expect(
      tester.getRect(find.text(label)).right,
      lessThan(buttonOf(tester, label).right + .01),
    );
  });

  testWidgets('no horizontal width overflows, at any usual text size', (
    tester,
  ) async {
    for (final width in const <double>[530, 559, 600, 700, 900]) {
      for (final scale in const [1.0, 1.3, 2.0]) {
        expect(
          await render(tester, width, textScale: scale),
          isNull,
          reason: 'a row $width wide at a text scale of $scale',
        );
      }
    }
  });

  // The other side: a tight fit would pass every case above.
  testWidgets('a label that fits is drawn whole, centred with its icon', (
    tester,
  ) async {
    expect(await render(tester, 900), isNull);

    for (final label in labels) {
      expect(scaleOf(tester, label), 1, reason: label);
      final text = find.text(label);
      final button = buttonOf(tester, label);
      final pair = tester.getRect(
        find.ancestor(of: text, matching: find.byType(Row)).first,
      );
      expect(pair.width, lessThan(button.width), reason: label);
      expect(pair.center.dx, moreOrLessEquals(button.center.dx), reason: label);
    }
  });

  // #666's phones - 320, 360, 390 and 412, less the page's padding - and 529,
  // the widest row that still stacks; its scales, and 1. At the 292 row the
  // square was 25 short at a scale of 2.
  testWidgets('no stacked width overflows, at any usual text size', (
    tester,
  ) async {
    for (final width in const <double>[292, 332, 362, 384, 529]) {
      for (final scale in const [1.0, 1.5, 1.75, 2.0]) {
        expect(
          await render(tester, width, textScale: scale),
          isNull,
          reason: 'a row $width wide at a text scale of $scale',
        );
      }
    }
  });

  testWidgets('a stacked label is drawn whole, inside its button', (
    tester,
  ) async {
    // A 320 phone at the largest text: "Play Alert" wraps between its words,
    // and a word wider than the button makes its label smaller. None breaks.
    expect(await render(tester, 292, textScale: 2), isNull);

    final heights = <double>{};
    for (final label in labels) {
      expect(lines(tester, label), label.split(' ').length, reason: label);
      final button = buttonOf(tester, label);
      final text = tester.getRect(find.text(label));
      expect(text.bottom, lessThanOrEqualTo(button.bottom), reason: label);
      heights.add(button.height);
    }
    expect(
      heights,
      hasLength(1),
      reason: 'the three buttons share the tallest one\'s height',
    );
  });

  // The other side: growing is for a label that needs it, not a new shape. A
  // 412 phone: "Play Alert" wraps between its words, each of which fits, and
  // the square still holds both lines.
  testWidgets('a stacked button stays square when its label fits', (
    tester,
  ) async {
    expect(await render(tester, 384), isNull);

    for (final label in labels) {
      expect(scaleOf(tester, label), 1, reason: label);
      final button = buttonOf(tester, label);
      expect(button.height, moreOrLessEquals(button.width), reason: label);
    }
  });

  // The horizontal floor is 72 and nothing grows it at a usual text size: the
  // label there is one line, smaller if it must be. Growing is for stacking.
  testWidgets('a horizontal button stays 72 tall', (tester) async {
    for (final width in const <double>[530, 900]) {
      for (final scale in const [1.0, 2.0]) {
        expect(await render(tester, width, textScale: scale), isNull);
        for (final label in labels) {
          expect(
            buttonOf(tester, label).height,
            moreOrLessEquals(72),
            reason: '$label in a row $width wide at a text scale of $scale',
          );
        }
      }
    }
  });

  // #740: every label inside its button, with no word broken.
  group('every locale', () {
    for (final locale in L10n.supportedLocales) {
      testWidgets('in ${locale.languageCode}', (tester) async {
        final l = lookupL10n(locale);
        for (final width in const <double>[292, 384, 530, 900]) {
          for (final scale in const [1.0, 1.3, 2.0]) {
            final where = 'a row $width wide at a text scale of $scale';
            expect(
              await render(tester, width, textScale: scale, locale: locale),
              isNull,
              reason: where,
            );
            for (final label in [
              l.deviceActionRemote,
              l.deviceActionPlayAlert,
              l.deviceActionReboot,
            ]) {
              final button = buttonOf(tester, label);
              final text = tester.getRect(find.text(label));
              expect(text.top, greaterThanOrEqualTo(button.top), reason: where);
              expect(
                text.bottom,
                lessThanOrEqualTo(button.bottom),
                reason: where,
              );
              expect(text.left, greaterThan(button.left - .01));
              expect(text.right, lessThan(button.right + .01));
              expect(
                lines(tester, label),
                width < 530
                    ? lessThanOrEqualTo(label.split(RegExp(r'\s')).length)
                    : 1,
                reason: '$label, $where',
              );
            }
          }
        }
      });
    }
  });
}
