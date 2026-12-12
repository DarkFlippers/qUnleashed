import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/info_panel.dart';
import 'package:qunleashed/theme/theme.dart';

void main() {
  final theme = buildAppTheme(Brightness.dark, const Color(0xFFCC241D));
  final colors = theme.extension<QAppColors>()!;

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

  InfoPanel panel({InfoPanelStatus? status}) => InfoPanel(
    caption: 'What the reader will meet',
    status: status,
    children: const [
      FactTable([('ATQA', Text('00 04')), ('SAK', Text('08'))]),
    ],
  );

  final lights = find.descendant(
    of: find.byType(InfoPanel),
    matching: find.byType(FadeTransition),
  );

  /// How lit the status light is now.
  double light(WidgetTester tester) =>
      tester.widget<FadeTransition>(lights).opacity.value;

  Color? lightColor(WidgetTester tester) =>
      (tester
                  .widget<Container>(
                    find.descendant(
                      of: lights,
                      matching: find.byType(Container),
                    ),
                  )
                  .decoration!
              as BoxDecoration)
          .color;

  testWidgets('lines its facts up behind one label column', (tester) async {
    await show(tester, panel());

    expect(
      tester.getTopLeft(find.text('00 04')).dx,
      tester.getTopLeft(find.text('08')).dx,
    );
    // A cell is as wide as its column: the label's own width is its text's.
    final widest = tester
        .renderObject<RenderBox>(find.text('ATQA'))
        .getMaxIntrinsicWidth(double.infinity);
    expect(
      tester.getTopLeft(find.text('00 04')).dx,
      closeTo(tester.getTopLeft(find.text('ATQA')).dx + widest + 24, 0.5),
      reason: 'right after the widest label',
    );
    expect(
      tester.widget<Text>(find.text('SAK')).style?.color,
      colors.textSecondary,
    );
  });

  testWidgets('blinks a lit light while live, and stills and dims it after', (
    tester,
  ) async {
    await show(
      tester,
      panel(status: const InfoPanelStatus('Emulating', live: true)),
    );
    expect(find.text('Emulating'), findsOneWidget);
    expect(lightColor(tester), colors.success);
    await tester.pump(const Duration(milliseconds: 600));
    expect(light(tester), lessThan(0.5));

    await show(
      tester,
      panel(status: const InfoPanelStatus('Stopped', live: false)),
    );
    expect(lightColor(tester), colors.textMuted);
    expect(light(tester), 1);
    await tester.pump(const Duration(milliseconds: 600));
    expect(light(tester), 1);
  });

  testWidgets('keeps its light still where motion is unwelcome', (
    tester,
  ) async {
    await show(
      tester,
      panel(status: const InfoPanelStatus('Emulating', live: true)),
      disableAnimations: true,
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(light(tester), 1);
  });

  testWidgets('without a caption, puts its status beside the first part', (
    tester,
  ) async {
    await show(
      tester,
      const InfoPanel(
        status: InfoPanelStatus('Emulating', live: true),
        children: [
          Text('04 A1 B2 C3'),
          FactTable([('SAK', Text('08'))]),
        ],
      ),
    );

    final status = tester.getRect(find.text('Emulating'));
    final first = tester.getRect(find.text('04 A1 B2 C3'));
    expect(status.left, greaterThan(first.right));
    expect(status.center.dy, closeTo(first.center.dy, 1));
    expect(status.bottom, lessThan(tester.getRect(find.text('SAK')).top));
  });

  testWidgets('has no light without a status', (tester) async {
    await show(tester, panel());

    expect(lights, findsNothing);
  });
}
