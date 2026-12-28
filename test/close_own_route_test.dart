import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/navigation.dart';

import 'open_above.dart';

/// [closeOwnRoute] asked twice before a frame is drawn: the page is closed by
/// then, and its context is still mounted.
void main() {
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
    await openAbove(tester, const Text('under'));
    await openAbove(tester, const Text('own'));

    await closeTwice(tester, 'own');
    expect(find.text('under'), findsOneWidget);
  });

  testWidgets('closes a page under another one, which stays', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Text('home')));
    await openAbove(tester, const Text('own'));
    await openAbove(tester, const Text('above'));

    await closeTwice(tester, 'own');
    expect(find.text('above'), findsOneWidget);
  });
}
