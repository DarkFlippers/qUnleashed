import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/check_line.dart';
import 'package:qunleashed/theme/theme.dart';

void main() {
  final theme = buildAppTheme(Brightness.dark, const Color(0xFFCC241D));
  final colors = theme.extension<QAppColors>()!;

  Future<void> line(WidgetTester tester, CheckState state) => tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: Scaffold(body: CheckLine('Reader found', state: state)),
    ),
  );

  Color? ink(WidgetTester tester) =>
      tester.widget<Text>(find.text('Reader found')).style?.color;

  testWidgets('spins while under way, its text at full strength', (
    tester,
  ) async {
    await line(tester, CheckState.busy);

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(Icon), findsNothing);
    expect(ink(tester), colors.textPrimary);
  });

  testWidgets('is checked once done, its text set back', (tester) async {
    await line(tester, CheckState.done);

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(
      tester.widget<Icon>(find.byIcon(Icons.check_circle)).color,
      colors.success,
    );
    expect(ink(tester), colors.textSecondary);
  });

  testWidgets('failed, is crossed in red', (tester) async {
    await line(tester, CheckState.failed);

    expect(tester.widget<Icon>(find.byIcon(Icons.cancel)).color, colors.danger);
    expect(ink(tester), colors.textSecondary);
  });

  testWidgets('stopped short, is not checked', (tester) async {
    await line(tester, CheckState.stopped);

    expect(find.byIcon(Icons.check_circle), findsNothing);
    expect(find.byIcon(Icons.pause_circle), findsOneWidget);
    expect(ink(tester), colors.textSecondary);
  });
}
