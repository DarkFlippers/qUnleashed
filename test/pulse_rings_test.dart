import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/pulse_rings.dart';
import 'package:qunleashed/theme/theme.dart';

void main() {
  Future<void> show(WidgetTester tester, {bool disableAnimations = false}) =>
      tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: disableAnimations),
            child: const Scaffold(body: PulseRings(child: Icon(Icons.nfc))),
          ),
        ),
      );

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
    await show(tester);
    final before = rings(tester);
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byIcon(Icons.nfc), findsOneWidget);
    expect(rings(tester), isNot(before));
  });

  testWidgets('keeps them still where motion is unwelcome', (tester) async {
    await show(tester, disableAnimations: true);
    final before = rings(tester);
    await tester.pump(const Duration(milliseconds: 400));

    expect(rings(tester), before);
  });
}
