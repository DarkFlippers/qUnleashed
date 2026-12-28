import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

NavigatorState navigator(WidgetTester tester) =>
    tester.state<NavigatorState>(find.byType(Navigator));

/// Opens [page] the way a file from another app is opened: over whatever is on
/// screen. Gives it the time [slide] to come in.
Future<void> openAbove(
  WidgetTester tester,
  Widget page, {
  Duration slide = const Duration(seconds: 1),
}) async {
  unawaited(
    navigator(tester).push(MaterialPageRoute<void>(builder: (_) => page)),
  );
  await tester.pump();
  await tester.pump(slide);
}

/// A file from another app, with something typed in it.
Future<void> openFileAbove(WidgetTester tester) async {
  await openAbove(tester, const Scaffold(body: TextField()));
  await tester.enterText(find.byType(TextField), 'typed');
}

/// Closes the page on top, which is gone by the end of it.
Future<void> closeTop(WidgetTester tester) async {
  navigator(tester).pop();
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}
