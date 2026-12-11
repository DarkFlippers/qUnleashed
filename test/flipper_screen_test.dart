import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/flipper_screen.dart';
import 'package:qunleashed/components/pixel_font.dart';
import 'package:qunleashed/components/pulse_rings.dart';
import 'package:qunleashed/theme/theme.dart';

void main() {
  final theme = buildAppTheme(Brightness.dark, const Color(0xFFCC241D));

  Future<void> show(
    WidgetTester tester,
    Widget child, {
    bool disableAnimations = false,
  }) => tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: disableAnimations),
        child: Scaffold(body: child),
      ),
    ),
  );

  FlipperScreenPanel panel({FlipperScreenStatus? status}) => FlipperScreenPanel(
    caption: 'What the reader will meet',
    status: status,
    children: const [
      Text('Blank card'),
      ScreenRule(),
      ScreenFacts([('UID', Text('04 A1 B2 C3')), ('SAK', Text('08'))]),
    ],
  );

  final lights = find.descendant(
    of: find.byType(FlipperScreenPanel),
    matching: find.byType(FadeTransition),
  );

  /// How lit the status light is now.
  double light(WidgetTester tester) =>
      tester.widget<FadeTransition>(lights).opacity.value;

  group('FlipperScreenPanel', () {
    testWidgets('sets its lines in the pixel face, in the screen ink', (
      tester,
    ) async {
      await show(tester, panel());

      final style = DefaultTextStyle.of(tester.element(find.text('Blank card')))
          .style;
      expect(style.fontFamily, kPixelFontFamily);
      expect(style.color, theme.extension<QAppColors>()!.screenBorder);
      expect(
        DefaultTextStyle.of(
          tester.element(find.text('What the reader will meet')),
        ).style.fontFamily,
        isNot(kPixelFontFamily),
        reason: 'the caption is the app speaking',
      );
    });

    testWidgets('lines its facts up behind one label column', (tester) async {
      await show(tester, panel());

      expect(
        tester.getTopLeft(find.text('04 A1 B2 C3')).dx,
        tester.getTopLeft(find.text('08')).dx,
      );
      expect(
        tester.getTopLeft(find.text('04 A1 B2 C3')).dx,
        greaterThan(tester.getTopRight(find.text('UID')).dx),
      );
    });

    testWidgets('blinks its light while live, and stills it after', (
      tester,
    ) async {
      await show(
        tester,
        panel(status: const FlipperScreenStatus('Emulating', live: true)),
      );
      expect(find.text('Emulating'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 600));
      expect(light(tester), lessThan(0.5));

      await show(
        tester,
        panel(status: const FlipperScreenStatus('Stopped', live: false)),
      );
      expect(light(tester), 1);
      await tester.pump(const Duration(milliseconds: 600));
      expect(light(tester), 1);
    });

    testWidgets('keeps its light still where motion is unwelcome', (
      tester,
    ) async {
      await show(
        tester,
        panel(status: const FlipperScreenStatus('Emulating', live: true)),
        disableAnimations: true,
      );
      await tester.pump(const Duration(milliseconds: 600));
      expect(light(tester), 1);
    });

    testWidgets('has no light without a status', (tester) async {
      await show(tester, panel());

      expect(lights, findsNothing);
    });
  });

  group('PulseRings', () {
    /// The rings' sizes now.
    List<double> rings(WidgetTester tester) => [
      for (final scale in tester.widgetList<Transform>(
        find.descendant(
          of: find.byType(PulseRings),
          matching: find.byType(Transform),
        ),
      ))
        scale.transform.getMaxScaleOnAxis(),
    ];

    testWidgets('spreads its rings from what it holds', (tester) async {
      await show(tester, const PulseRings(child: Icon(Icons.nfc)));
      final before = rings(tester);
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byIcon(Icons.nfc), findsOneWidget);
      expect(rings(tester), isNot(before));
    });

    testWidgets('keeps them still where motion is unwelcome', (tester) async {
      await show(
        tester,
        const PulseRings(child: Icon(Icons.nfc)),
        disableAnimations: true,
      );
      final before = rings(tester);
      await tester.pump(const Duration(milliseconds: 400));

      expect(rings(tester), before);
    });
  });
}
