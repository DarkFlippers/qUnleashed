// What a single-choice option looks like and says, wherever it is drawn.
//
// `ChoiceRow` replaced seven hand-rolled rows (#472), so what is pinned here
// is what every picker gets: a radio rather than a check circle, a chosen
// option a screen reader can name, a subtitle that is never cut, and an
// option that looks and reads as unavailable while its list cannot be chosen
// from.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/cardlist.dart';
import 'package:qunleashed/components/choice_row.dart';
import 'package:qunleashed/pages/devices/widgets/firmware_card.dart';

import 'choice_row_chosen.dart';
import 'pump_fresh.dart';

void main() {
  /// Two options in a grouped list, as the settings pages hold them: the
  /// card's `InkWell` takes the tap, the row draws and announces the choice.
  Future<void> pumpPicker(
    WidgetTester tester, {
    String subtitle = 'Tested releases',
    Size window = const Size(360, 600),
    double textScale = 1,
    bool enabled = true,
  }) => pumpFresh(
    tester,
    window: window,
    textScale: textScale,
    home: Scaffold(
      body: ListView(
        children: [
          GroupedCardList<String>(
            items: const ['Stable', 'Development'],
            onTap: (_) => enabled ? () {} : null,
            itemBuilder: (context, item) => ChoiceRow(
              title: item,
              subtitle: item == 'Stable' ? subtitle : 'Every build',
              selected: item == 'Stable',
              enabled: enabled,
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
    // The mark for "any number of these", which six of the seven rows it
    // replaced drew.
    expect(find.byIcon(Icons.check_circle), findsNothing);
  });

  testWidgets('says which option is chosen, and that they are a group', (
    tester,
  ) async {
    // Android's flags; the case below is what Apple platforms add.
    final semantics = tester.ensureSemantics();
    await pumpPicker(tester);

    expect(
      tester.getSemantics(find.text('Stable')),
      isSemantics(
        hasCheckedState: true,
        isChecked: true,
        hasSelectedState: false,
        hint: '',
        hasEnabledState: true,
        isEnabled: true,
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
        hasSelectedState: false,
        hint: '',
        isInMutuallyExclusiveGroup: true,
        hasTapAction: true,
      ),
      reason:
          'TalkBack reads the checked state; selected and the hint are '
          'for VoiceOver alone',
    );
    semantics.dispose();
  });

  // On iOS `checked` is not enough: VoiceOver reads no value for a node in a
  // mutually exclusive group, so the chosen row has to be `selected` and the
  // others have to say they are not. macOS gets the same flags because
  // `RawRadio` sets them there too.
  testWidgets(
    'says which option is chosen to VoiceOver too',
    (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpPicker(tester);

      expect(
        tester.getSemantics(find.text('Stable')),
        isSemantics(
          isSelected: true,
          isChecked: true,
          hint: '',
          isInMutuallyExclusiveGroup: true,
          hasTapAction: true,
        ),
        reason: 'the chosen row is not also announced as not selected',
      );
      final unselected = WidgetsLocalizations.of(
        tester.element(find.text('Development')),
      ).radioButtonUnselectedLabel;
      expect(
        tester.getSemantics(find.text('Development')),
        isSemantics(
          isSelected: false,
          isChecked: false,
          hint: unselected,
          isInMutuallyExclusiveGroup: true,
        ),
      );
      semantics.dispose();
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    }),
  );

  // The seventh caller, and the only one not in a settings page: the firmware
  // card's `SettingsDropdown`, whose dialog both the update-channel and the
  // build-variant rows open over the device page.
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
    // Two 'Stable's now: the closed dropdown's value, and the dialog's row.
    expect(
      drawnChosen(tester, find.text('Stable').last),
      isTrue,
      reason: 'the current value is the chosen row',
    );
    expect(find.byIcon(Icons.radio_button_checked), findsOneWidget);

    await tester.tap(find.text('Development'));
    await tester.pumpAndSettle();
    expect(picked, 'Development');
    expect(find.byType(ChoiceRow), findsNothing, reason: 'the dialog closed');
  });

  // Flibler's and App updates' lists while they are busy: the card takes no
  // tap, and the row has to say so - an `InkWell` with none drops the action
  // without marking anything disabled.
  testWidgets('a row that cannot be chosen is faded, and says so', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpPicker(tester, enabled: false);

    expect(
      tester.getSemantics(find.text('Stable')),
      isSemantics(
        hasEnabledState: true,
        isEnabled: false,
        hasCheckedState: true,
        isChecked: true,
        isInMutuallyExclusiveGroup: true,
        hasTapAction: false,
      ),
    );
    double opacityOf(String label) => tester
        .widget<Opacity>(
          find.descendant(
            of: find.ancestor(
              of: find.text(label),
              matching: find.byType(ChoiceRow),
            ),
            matching: find.byType(Opacity),
          ),
        )
        .opacity;
    expect(opacityOf('Stable'), lessThan(1));
    expect(opacityOf('Development'), lessThan(1));

    await pumpPicker(tester);
    expect(opacityOf('Stable'), 1, reason: 'and whole once it can be');
    semantics.dispose();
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
