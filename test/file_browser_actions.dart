// What a test does to a row of the Files page.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/archive/browser/widgets/file_table.dart';

import 'archive_fakes.dart';

Future<void> tap(WidgetTester tester, Finder what) async {
  await tester.tap(what);
  await settle(tester);
}

/// Picks [action] in the menu a right-click on [name] opens.
Future<void> pick(WidgetTester tester, String name, String action) async {
  await tester.tapAt(
    tester.getCenter(find.text(name)),
    buttons: kSecondaryMouseButton,
  );
  await settle(tester);
  await tap(tester, find.text(action));
}

/// Where a file is renamed, in its row.
final nameEditor = find.descendant(
  of: find.byType(FileTableRow),
  matching: find.byType(TextField),
);
