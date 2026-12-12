// What a single-choice option looks like and says, wherever it is drawn.
//
// `ChoiceRow` replaced seven hand-rolled rows (#472), so what is pinned here
// is what every picker gets: a radio rather than a check circle, a chosen
// option a screen reader can name, and a subtitle that is never cut.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/cardlist.dart';
import 'package:qunleashed/components/choice_row.dart';
import 'package:qunleashed/pages/devices/widgets/firmware_card.dart';

import 'pump_fresh.dart';

void main() {
  /// Two options in a grouped list, as the settings pages hold them: the
  /// card's `InkWell` takes the tap, the row draws and announces the choice.
  Future<void> pumpPicker(
    WidgetTester tester, {
    String chosen = 'Stable',
    String subtitle = 'Tested releases',
    Size window = const Size(360, 600),
    double textScale = 1,
  }) => pumpFresh(
    tester,
    window: window,
    textScale: textScale,
    home: Scaffold(
      body: ListView(
        children: [
          GroupedCardList<String>(
            items: const ['Stable', 'Development'],
            onTap: (_) => () {},
            itemBuilder: (context, item) => ChoiceRow(
              title: item,
              subtitle: item == 'Stable' ? subtitle : 'Every build',
              selected: item == chosen,
            ),
          ),
        ],
      ),
    ),
  );

  testWidgets('draws a radio, filled for the chosen option only', (
    tester,
  ) async {
    await pumpPicker(tester);

    expect(find.byIcon(Icons.radio_button_checked), findsOneWidget);
    expect(find.byIcon(Icons.radio_button_off), findsOneWidget);
    expect(
      find.descendant(
        of: find.ancestor(
          of: find.text('Stable'),
          matching: find.byType(ChoiceRow),
        ),
        matching: find.byIcon(Icons.radio_button_checked),
      ),
      findsOneWidget,
      reason: 'the filled mark is on the chosen row',
    );
    // The mark for "any number of these", which six of the seven pickers drew.
    expect(find.byIcon(Icons.check_circle), findsNothing);
  });

  testWidgets('says which option is chosen, and that they are a group', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpPicker(tester);

    expect(
      tester.getSemantics(find.text('Stable')),
      isSemantics(
        hasCheckedState: true,
        isChecked: true,
        isInMutuallyExclusiveGroup: true,
        hasTapAction: true,
      ),
      reason: 'one node, the tap and the state together',
    );
    expect(
      tester.getSemantics(find.text('Development')),
      isSemantics(
        hasCheckedState: true,
        isChecked: false,
        isInMutuallyExclusiveGroup: true,
        hasTapAction: true,
      ),
    );
    semantics.dispose();
  });

  // The seventh caller, and the only one not in a settings page: the firmware
  // card's channel picker, which is a dialog over the device page.
  testWidgets('is what the firmware card\'s picker dialog draws', (
    tester,
  ) async {
    String? picked;
    await pumpFresh(
      tester,
      window: const Size(360, 640),
      home: Scaffold(
        body: SettingsDropdown<String>(
          title: 'Update Channel',
          value: 'Stable',
          items: const ['Stable', 'Development'],
          labelOf: (item) => item,
          descriptionOf: (item) => 'about $item',
          accent: const Color(0xFFCC241D),
          placeholder: 'Unavailable',
          onChanged: (item) => picked = item,
        ),
      ),
    );

    await tester.tap(find.text('Stable'));
    await tester.pumpAndSettle();
    expect(find.byType(ChoiceRow), findsNWidgets(2));
    expect(find.byIcon(Icons.radio_button_checked), findsOneWidget);

    await tester.tap(find.text('Development'));
    await tester.pumpAndSettle();
    expect(picked, 'Development');
    expect(find.byType(ChoiceRow), findsNothing, reason: 'the dialog closed');
  });

  testWidgets('draws a long subtitle whole, on a phone at a large text size', (
    tester,
  ) async {
    const url = 'https://tiles.example.org/styles/dark-matter/{z}/{x}/{y}.png';
    await pumpPicker(
      tester,
      subtitle: url,
      window: const Size(320, 900),
      textScale: 2,
    );
    expect(tester.takeException(), isNull);

    final paragraph = tester.renderObject<RenderParagraph>(find.text(url));
    expect(paragraph.didExceedMaxLines, isFalse);
    final tops = paragraph
        .getBoxesForSelection(
          const TextSelection(baseOffset: 0, extentOffset: url.length),
        )
        .map((box) => box.top)
        .toSet();
    expect(
      tops.length,
      greaterThan(1),
      reason: 'far wider than the row, so one line would be one that cut it',
    );
  });
}
