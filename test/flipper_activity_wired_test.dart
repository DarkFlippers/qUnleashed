import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The update asks about the work the app counts on its one client, so it
/// has to read that client's activity, and no other.
///
/// A source-text guard: `_initCore` and `_runApp` cannot run in a test, and a
/// controller built on `FlipperActivity()` instead of `client.activity`
/// passes every behavioural test there is while the question it exists for
/// never comes (#549).
void main() {
  test("every activity is a client's", () {
    final built = <String>[];
    for (final file in Directory('lib').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      final path = file.path.replaceAll('\\', '/');
      if (path == 'lib/services/flipper_activity.dart') continue;
      if (file.readAsStringSync().contains('FlipperActivity()')) {
        built.add(path);
      }
    }
    expect(built, isEmpty);
  });

  test("the app update reads the app client's activity", () {
    final main = File('lib/main.dart').readAsStringSync();
    expect(main, contains('AppUpdateController(activity: client.activity)'));
  });
}
