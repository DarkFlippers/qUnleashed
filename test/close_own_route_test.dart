import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/navigation.dart';

/// [closeOwnRoute] asked twice before a frame is drawn: the page is closed by
/// then, and its context is still mounted.
void main() {
  Future<void> open(WidgetTester tester, String page) async {
    unawaited(
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .push(MaterialPageRoute<void>(builder: (_) => Text(page))),
    );
    await tester.pumpAndSettle();
  }

  Future<void> closeTwice(WidgetTester tester, String page) async {
    final context = tester.element(find.text(page, skipOffstage: false));
    closeOwnRoute(context);
    closeOwnRoute(context);
    await tester.pumpAndSettle();
    expect(find.text(page, skipOffstage: false), findsNothing);
  }

  testWidgets('closes the page on top, and not the one under it too', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: Text('home')));
    await open(tester, 'under');
    await open(tester, 'own');

    await closeTwice(tester, 'own');
    expect(find.text('under'), findsOneWidget);
  });

  testWidgets('closes a page under another one, which stays', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Text('home')));
    await open(tester, 'own');
    await open(tester, 'above');

    await closeTwice(tester, 'own');
    expect(find.text('above'), findsOneWidget);
  });
}
