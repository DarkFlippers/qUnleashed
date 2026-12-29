// A guard on Swift Package Manager staying on for the Apple builds (#283),
// which no build this project runs on a pull request can check: turning it off
// leaves every job green. The comment above the key in `pubspec.yaml` says what
// it would cost; this only makes that comment hard to skip.
import 'package:flutter_test/flutter_test.dart';

import 'source_code.dart';

void main() {
  test('pubspec.yaml turns Swift Package Manager on for the project', () {
    // Anywhere in the `config:` block, so another key or a comment beside it
    // does not matter, while a commented-out key, or one that has moved out of
    // the block, does not count. No other section of this file has a
    // `config:` key.
    final key = RegExp(
      r'^  config:\r?\n(?:    .*\r?\n)*?    enable-swift-package-manager: true\r?$',
      multiLine: true,
    );
    expect(
      key.hasMatch(readSource('pubspec.yaml')),
      isTrue,
      reason:
          'pubspec.yaml no longer turns Swift Package Manager on under '
          '`flutter: config:`; see the comment above that key for what off '
          'costs.',
    );
  });
}
