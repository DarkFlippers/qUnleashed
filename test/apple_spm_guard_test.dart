// A guard on Swift Package Manager staying on for the Apple builds, which no
// build this project runs on a pull request can check.
//
// `pubspec.yaml` turns it on for the project (#283), and turning it back off
// breaks nothing any job sees. The release build stays green while Firebase
// goes back to 12.19.3, its last CocoaPods release, though firebase_core pins
// 13.2.0 for Swift Package Manager; and `sentry_flutter` 10, which needs it, is
// out of reach again (ADR 0013 §7). So the key is pinned here, and the comment
// above it says why.
//
// Deleting the key would be harmless today, since it is Flutter's default and
// no runner overrides it any more, but this fails on that too: the key is what
// keeps a Mac whose own `flutter config` says otherwise building the same app.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('pubspec.yaml turns Swift Package Manager on for the project', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    // Anchored to the indent, so a commented-out key, or one that has moved out
    // of `flutter: config:`, does not count. No other section of this file has
    // a `config:` key.
    final key = RegExp(
      r'^  config:\r?\n    enable-swift-package-manager: true\r?$',
      multiLine: true,
    );
    expect(
      key.hasMatch(pubspec),
      isTrue,
      reason:
          'pubspec.yaml no longer turns Swift Package Manager on under '
          '`flutter: config:`. Off, the Apple builds take Firebase 12.19.3 from '
          'CocoaPods instead of the 13.2.0 firebase_core pins, and '
          'sentry_flutter 10 cannot build. See the comment above the key.',
    );
  });
}
