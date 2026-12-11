import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/two_pane.dart';

import 'view_size.dart';

void main() {
  Future<void> page(
    WidgetTester tester,
    double width, {
    double height = 700,
  }) async {
    sizeView(tester, Size(width, height));
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: TwoPane(
            header: Text('steps'),
            start: SizedBox(height: 300, child: Text('controls')),
            end: SizedBox(height: 300, child: Text('subject')),
          ),
        ),
      ),
    );
  }

  Offset at(WidgetTester tester, String text) =>
      tester.getTopLeft(find.text(text));

  testWidgets('a wide page puts the controls beside their subject', (
    tester,
  ) async {
    await page(tester, TwoPane.wideFrom);

    expect(at(tester, 'subject').dy, at(tester, 'controls').dy);
    expect(at(tester, 'subject').dx, greaterThan(at(tester, 'controls').dx));
    expect(at(tester, 'steps').dy, lessThan(at(tester, 'controls').dy));
  });

  testWidgets('across the breakpoint the panes keep their state', (
    tester,
  ) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    Widget page() => MaterialApp(
      home: Scaffold(
        body: TwoPane(
          start: TextField(key: const Key('field')),
          end: const Text('subject'),
        ),
      ),
    );
    sizeView(tester, const Size(TwoPane.wideFrom, 700));
    await tester.pumpWidget(page());
    await tester.enterText(find.byKey(const Key('field')), 'half');
    final state = tester.state(find.byType(EditableText));

    sizeView(tester, const Size(TwoPane.wideFrom - 1, 700));
    await tester.pump();

    expect(tester.state(find.byType(EditableText)), same(state));
    expect(find.text('half'), findsOneWidget);
  });

  testWidgets('a narrow page puts the controls first', (tester) async {
    await page(tester, TwoPane.wideFrom - 1);

    expect(at(tester, 'subject').dx, at(tester, 'controls').dx);
    expect(at(tester, 'subject').dy, greaterThan(at(tester, 'controls').dy));
  });

  testWidgets('a very wide page keeps its lines short, and centred', (
    tester,
  ) async {
    await page(tester, 2000);

    final left = at(tester, 'steps').dx;
    expect(left, (2000 - TwoPane.maxWidth) / 2);
  });

  testWidgets('a short window scrolls the page', (tester) async {
    await page(tester, 400, height: 400);

    expect(tester.takeException(), isNull);
    await tester.drag(find.text('controls'), const Offset(0, -300));
    await tester.pump();
    expect(at(tester, 'controls').dy, lessThan(0));
  });
}
