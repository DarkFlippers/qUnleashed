import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/step_strip.dart';
import 'package:qunleashed/theme/theme.dart';

import 'view_size.dart';

void main() {
  Future<void> strip(
    WidgetTester tester, {
    required int current,
    bool currentDone = false,
    double width = 800,
  }) async {
    sizeView(tester, Size(width, 600));
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
        home: Scaffold(
          body: StepStrip(
            labels: const ['Card 04A1B2C3', 'Capture', 'Test', 'Save'],
            current: current,
            currentDone: currentDone,
          ),
        ),
      ),
    );
  }

  final checks = find.byIcon(Icons.check);

  testWidgets('checks the steps behind, numbers the rest', (tester) async {
    await strip(tester, current: 2);

    expect(checks, findsNWidgets(2));
    expect(
      tester.getCenter(checks.last).dx,
      lessThan(tester.getCenter(find.text('3')).dx),
    );
    expect(find.text('3'), findsOneWidget);
    expect(find.text('4'), findsOneWidget);
    expect(find.text('1'), findsNothing);
  });

  testWidgets('the current step is bold, and selected for a reader', (
    tester,
  ) async {
    await strip(tester, current: 1);

    expect(
      tester.widget<Text>(find.text('Capture')).style?.fontWeight,
      FontWeight.w700,
    );
    expect(
      tester.widget<Text>(find.text('Test')).style?.fontWeight,
      FontWeight.w400,
    );
    expect(
      tester.getSemantics(find.text('Capture')),
      matchesSemantics(
        isSelected: true,
        label: '2\nCapture',
        hasSelectedState: true,
      ),
    );
  });

  testWidgets('a last step done is checked too', (tester) async {
    await strip(tester, current: 3, currentDone: true);

    expect(checks, findsNWidgets(4));
  });

  testWidgets('a phone names only the current step, the rest on a press', (
    tester,
  ) async {
    await strip(tester, current: 1, width: 320);

    expect(tester.takeException(), isNull);
    expect(find.text('Capture'), findsOneWidget);
    expect(find.text('Card 04A1B2C3'), findsNothing);
    expect(checks, findsOneWidget);
    expect(find.bySemanticsLabel('Card 04A1B2C3'), findsOneWidget);
    expect(
      tester.getSemantics(find.bySemanticsLabel('Capture')),
      matchesSemantics(
        label: 'Capture',
        isSelected: true,
        hasSelectedState: true,
      ),
    );

    await tester.longPress(find.byTooltip('Save'));
    await tester.pump();
    expect(find.text('Save'), findsOneWidget);
  });

  testWidgets('names every step where they fit', (tester) async {
    await strip(tester, current: 1);

    for (final label in ['Card 04A1B2C3', 'Capture', 'Test', 'Save']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    expect(find.byType(Tooltip), findsNothing);
  });
}
