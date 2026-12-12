import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/devices/widgets/cards/device_actions_row.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/theme/theme.dart';

import 'view_size.dart';

/// Built once: `buildAppTheme` runs an HSL loop per call.
final ThemeData _theme = buildAppTheme(
  Brightness.dark,
  const Color(0xFFCC241D),
);

/// That an action button's label ends in an ellipsis rather than overflowing.
///
/// The three buttons put the icon beside the label once each is 170 wide - a
/// row of 530 - and the label sat in that `Row` with no flex factor. The row
/// laid it out at its full width, so its `maxLines: 1` and ellipsis never
/// applied and a long label ran past the button. #562.
///
/// The test font draws every glyph as a square of the font size, so "Play
/// Alert" at 14 is 140 wide; with the 26 icon and the 10 gap that already
/// fills a 170 button at a scale of 1, and at 1.3 it is well past it. Every
/// width here is therefore pessimistic against the real font.
void main() {
  /// The label's paragraph, and whether it had to truncate.
  bool exceeded(WidgetTester tester, String label) =>
      tester.renderObject<RenderParagraph>(find.text(label)).didExceedMaxLines;

  /// Builds the row [width] wide at [textScale], and returns what it threw.
  Future<Object?> render(
    WidgetTester tester,
    double width, {
    double textScale = 1,
  }) async {
    // From an empty tree every time: a `RenderFlex` reports its overflow once
    // per render object, so a second overflowing width in one case would
    // throw nothing and read as a pass.
    await tester.pumpWidget(const SizedBox.shrink());
    sizeView(tester, Size(width, 400));
    await tester.pumpWidget(
      MaterialApp(
        theme: _theme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              child: DeviceActionsRow(
                onRemoteControl: () {},
                onPlayAlert: () {},
                onReboot: () {},
              ),
            ),
          ),
        ),
      ),
    );
    return tester.takeException();
  }

  // Right at the turn, where the buttons are narrowest, at the top of
  // Android's ordinary font-size slider: the case the issue estimated.
  testWidgets('a label too long for its button ends in an ellipsis', (
    tester,
  ) async {
    expect(await render(tester, 530, textScale: 1.3), isNull);

    expect(exceeded(tester, l10n.deviceActionPlayAlert), isTrue);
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

  // The other side. The fit is loose, so a label that fits keeps its own
  // width and the icon and label stay a centred pair; a tight one - an
  // `Expanded` - would stretch the label across the button and push the icon
  // to its edge.
  testWidgets('a label that fits is drawn whole, centred with its icon', (
    tester,
  ) async {
    expect(await render(tester, 900), isNull);

    for (final label in [
      l10n.deviceActionRemote,
      l10n.deviceActionPlayAlert,
      l10n.deviceActionReboot,
    ]) {
      expect(exceeded(tester, label), isFalse, reason: label);
      final text = find.text(label);
      final button = tester.getRect(
        find.ancestor(of: text, matching: find.byType(InkWell)),
      );
      final pair = tester.getRect(
        find.ancestor(of: text, matching: find.byType(Row)).first,
      );
      expect(pair.width, lessThan(button.width), reason: label);
      expect(pair.center.dx, moreOrLessEquals(button.center.dx), reason: label);
    }
  });
}
