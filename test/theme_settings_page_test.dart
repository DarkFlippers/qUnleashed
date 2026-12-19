import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/cardlist.dart';
import 'package:qunleashed/components/theme_swatch.dart';
import 'package:qunleashed/pages/option/pages/theme.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'view_size.dart';

/// The Theme settings screen, one control per axis: the two automatic rows
/// as switches, preset balls, accent balls.
///
/// The controller is a `static final instance` singleton, so every test
/// starts from the defaults - both axes automatic - and the taps below are
/// the only writers.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late QAppThemeController theme;

  setUp(() async {
    SharedPreferences.setMockInitialValues(const {});
    theme = QAppThemeController.instance;
    // The synchronous half of each setter is what matters here; the tails
    // write into the mock store above and are dropped. Re-setting an
    // unchanged axis is a no-op, so this only moves a leaked singleton.
    await theme.setAccent(null);
    await theme.setBrightness(QBrightness.system);
  });

  // A surface tall enough for every section to be on screen: the accent
  // section wraps twenty-odd balls, and a test that taps a ball off screen
  // tests nothing.
  Future<void> pumpPage(WidgetTester tester) async {
    sizeView(tester, const Size(800, 2400));
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
        home: const ThemeSettingsPage(),
      ),
    );
    await tester.pump();
  }

  Finder swatch(String semanticLabel) => find.byWidgetPredicate(
    (w) => w is ThemeSwatch && w.semanticLabel == semanticLabel,
  );

  // The preset balls are the ones whose label names a pair - "Dark, Red".
  // The brightness-only balls are split too (surface over the accent the
  // theme answers with) but their label names one axis only, and the accent
  // balls are single-coloured and ring on the accent axis alone, so a tap on
  // a preset also rings the accent ball of its colour.
  Finder selectedPresetBalls() => find.byWidgetPredicate(
    (w) => w is ThemeSwatch && w.selected && w.semanticLabel.contains(','),
  );

  group('preset balls', () {
    testWidgets('a tap sets both axes at once, and only that ball is chosen', (
      tester,
    ) async {
      await pumpPage(tester);

      await tester.tap(swatch('Dark, Red'));
      await tester.pumpAndSettle();

      expect(theme.brightnessChoice, QBrightness.dark);
      expect(theme.accentChoice.color, const Color(0xFFCC241D));
      expect(
        selectedPresetBalls(),
        findsOneWidget,
        reason: 'exactly the tapped preset carries the ring',
      );
    });

    testWidgets('a pair no preset draws clears every ball', (tester) async {
      await pumpPage(tester);

      // The automatic accent is not a manual colour, so no preset matches
      // while both axes are automatic - and a manual accent over the
      // system brightness is likewise not one of the four.
      expect(selectedPresetBalls(), findsNothing);

      await tester.tap(swatch('Blue'));
      await tester.pumpAndSettle();

      expect(
        selectedPresetBalls(),
        findsNothing,
        reason: 'a manual accent over the system brightness is no preset',
      );
      expect(
        find.byWidgetPredicate(
          (w) => w is ThemeSwatch && w.selected && w.top == w.bottom,
        ),
        findsOneWidget,
        reason: 'the accent axis rings its own ball',
      );
    });

    testWidgets('a screen reader hears the pair, and which ball is chosen', (
      tester,
    ) async {
      await pumpPage(tester);
      final handle = tester.ensureSemantics();

      await tester.tap(swatch('Dark, Red'));
      await tester.pumpAndSettle();

      expect(
        tester.getSemantics(swatch('Dark, Red')),
        isSemantics(
          label: 'Dark, Red',
          hasCheckedState: true,
          isChecked: true,
          isButton: true,
          isInMutuallyExclusiveGroup: true,
          hasTapAction: true,
        ),
        reason: 'one node, the tap and the state together',
      );
      handle.dispose();
    });
  });

  group('automatic rows', () {
    testWidgets(
      'switching the accent row on hands the accent back to the firmware',
      (tester) async {
        await theme.setAccent(const Color(0xFF2196F3));
        await pumpPage(tester);

        await tester.tap(find.text('Match firmware'));
        await tester.pumpAndSettle();

        expect(
          theme.accentChoice.color,
          isNull,
          reason: 'the firmware answers',
        );
        expect(theme.brightnessChoice, QBrightness.system, reason: 'untouched');
      },
    );

    testWidgets(
      'switching the accent row off freezes the colour it was answering with',
      (tester) async {
        await pumpPage(tester);
        // The colour the firmware was giving it, read before the switch flips.
        final answered = theme.accent;

        await tester.tap(find.text('Match firmware'));
        await tester.pumpAndSettle();

        expect(
          theme.accentChoice,
          ThemeAccentChoice.manual(answered),
          reason: 'the colour becomes the manual accent',
        );
      },
    );

    testWidgets(
      'switching the brightness row off freezes the platform brightness',
      (tester) async {
        await pumpPage(tester);
        final wasDark = theme.brightness == Brightness.dark;

        await tester.tap(find.text('Match system'));
        await tester.pumpAndSettle();

        expect(
          theme.brightnessChoice,
          wasDark ? QBrightness.dark : QBrightness.light,
          reason: 'the value the platform was giving becomes manual',
        );
        expect(theme.accentChoice.color, isNull, reason: 'untouched');
      },
    );

    testWidgets(
      'Match system hands the brightness back without moving the accent',
      (tester) async {
        await theme.setBrightness(QBrightness.dark);
        await theme.setAccent(const Color(0xFF2196F3));
        await pumpPage(tester);

        await tester.tap(find.text('Match system').first);
        await tester.pumpAndSettle();

        expect(theme.brightnessChoice, QBrightness.system);
        expect(
          theme.accentChoice.color,
          const Color(0xFF2196F3),
          reason: 'untouched',
        );
      },
    );

    testWidgets('both rows can be on at once - they are not one group', (
      tester,
    ) async {
      await theme.setBrightness(QBrightness.dark);
      await theme.setAccent(const Color(0xFF2196F3));
      await pumpPage(tester);

      await tester.tap(find.text('Match firmware'));
      await tester.tap(find.text('Match system').first);
      await tester.pumpAndSettle();

      expect(theme.accentChoice.color, isNull);
      expect(theme.brightnessChoice, QBrightness.system);
      expect(
        tester.widgetList<Switch>(find.byType(Switch)).where((s) => s.value),
        hasLength(2),
        reason: 'both switches read as on, one per axis',
      );
    });

    testWidgets('a click on the switch itself flips the axis once', (
      tester,
    ) async {
      await pumpPage(tester);

      // The switch sits inside the row's InkWell, so a click on it is inside
      // both hit targets. If both tap paths fired on one click the axis
      // would toggle twice and land back where it started - the switch would
      // never answer. One click, one toggle.
      await tester.tap(
        find.descendant(
          of: find.ancestor(
            of: find.text('Match firmware'),
            matching: find.byType(GroupedCard),
          ),
          matching: find.byType(Switch),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        theme.accentChoice.color,
        isNotNull,
        reason: 'the click froze the accent - it toggled once, not twice',
      );
    });

    testWidgets('two taps in one frame each register', (tester) async {
      await pumpPage(tester);

      // Two taps before any frame: the switch widget still holds its old
      // value for both, so a switch answering with the value it computed
      // would re-set the axis the first tap already moved - the early return
      // eats the second tap. On a device whose frames are slow enough to
      // feel, that is a switch answering every other tap. The row's own tap
      // path reads the live axis and never had the problem, which is why
      // both paths run one closure. See `_switchRow`.
      final accentSwitch = find.byType(Switch).first;
      expect(tester.widget<Switch>(accentSwitch).value, isTrue);

      await tester.tap(accentSwitch);
      await tester.tap(accentSwitch);
      await tester.pumpAndSettle();

      expect(
        theme.accentChoice.color,
        isNull,
        reason: 'flipped off then on again - both taps registered',
      );
    });
  });

  group('accent balls', () {
    testWidgets('a tap changes only the accent', (tester) async {
      await theme.setBrightness(QBrightness.dark);
      await pumpPage(tester);

      await tester.tap(swatch('Blue'));
      await tester.pumpAndSettle();

      expect(
        theme.accentChoice,
        const ThemeAccentChoice.manual(Color(0xFF2196F3)),
      );
      expect(theme.brightnessChoice, QBrightness.dark, reason: 'untouched');
    });

    testWidgets('the firmware colours come first in the row', (tester) async {
      await pumpPage(tester);

      // The manual accent balls are the ones whose two halves are the same
      // colour; the preset balls split brightness over accent.
      final labels = tester
          .widgetList<ThemeSwatch>(find.byType(ThemeSwatch))
          .where((w) => w.top == w.bottom)
          .map((w) => w.semanticLabel)
          .toList();

      expect(labels.take(2), [
        'Red',
        'Orange',
      ], reason: "the app's own identity leads the palette");
    });
  });

  group('brightness-only balls', () {
    testWidgets('a tap moves the brightness axis and nothing else', (
      tester,
    ) async {
      await theme.setAccent(const Color(0xFF2196F3));
      await pumpPage(tester);

      await tester.tap(swatch('Dark'));
      await tester.pumpAndSettle();

      expect(theme.brightnessChoice, QBrightness.dark);
      expect(
        theme.accentChoice.color,
        const Color(0xFF2196F3),
        reason: 'the accent axis is untouched',
      );
      expect(
        find.byWidgetPredicate(
          (w) => w is ThemeSwatch && w.semanticLabel == 'Dark' && w.selected,
        ),
        findsOneWidget,
        reason: 'the tapped ball carries the ring',
      );
    });

    testWidgets('a standard preset outrings its brightness-only twin', (
      tester,
    ) async {
      await theme.setBrightness(QBrightness.dark);
      await theme.setAccent(const Color(0xFFCC241D));
      await pumpPage(tester);

      // Dark over red is the "Dark, Red" preset: the split ball rings, and
      // the brightness-only one stays unlit - one ball, one ring.
      expect(selectedPresetBalls(), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (w) => w is ThemeSwatch && w.semanticLabel == 'Dark' && w.selected,
        ),
        findsNothing,
        reason: 'the standard preset takes the ring',
      );
    });

    testWidgets('a pair no preset draws rings the brightness ball', (
      tester,
    ) async {
      await theme.setBrightness(QBrightness.dark);
      await theme.setAccent(const Color(0xFF2196F3));
      await pumpPage(tester);

      expect(selectedPresetBalls(), findsNothing);
      expect(
        find.byWidgetPredicate(
          (w) => w is ThemeSwatch && w.semanticLabel == 'Dark' && w.selected,
        ),
        findsOneWidget,
        reason: 'dark over blue is the brightness ball, and only it',
      );
    });
  });

  group('page shape', () {
    testWidgets('the automatic rows lead the page', (tester) async {
      await pumpPage(tester);

      // The user asked for the switches first; a reordering regression here
      // would put the ball sections back on top.
      expect(
        tester.getTopLeft(find.text('Automatic')).dy,
        lessThan(tester.getTopLeft(find.text('Presets')).dy),
        reason: 'automatic section before presets',
      );
      expect(
        tester.getTopLeft(find.text('Presets')).dy,
        lessThan(tester.getTopLeft(find.text('Accent')).dy),
        reason: 'presets before accents',
      );
    });

    testWidgets('the brightness has no segmented button any more', (
      tester,
    ) async {
      await pumpPage(tester);

      expect(
        find.byType(SegmentedButton<QBrightness>),
        findsNothing,
        reason: 'the switch rows and the preset balls own both axes now',
      );
    });
  });
}
