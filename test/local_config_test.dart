// Keeps the files that hold somebody's keys out of the repository, by name.
//
// The secret scan in CI (`.github/scripts/scan_secrets.sh`) reads contents, so
// it finds a key in a file nobody thought of. It cannot read a keystore, which
// is binary, or tell that `storePassword=hunter2` is a password. For those the
// name is all there is.
//
// It asserts the outcome and not only the rule, because an ignore rule is
// silent against `git add -f`, against a file that existed before the rule, and
// against a name nobody anticipated.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'source_files.dart';

/// The local config files, by the names docs/local-config.md gives them.
const _localFiles = [
  'lib/services/notifications/firebase_options.dart',
  'android/app/google-services.json',
  'ios/Runner/GoogleService-Info.plist',
  'macos/Runner/GoogleService-Info.plist',
  'android/key.properties',
  'android/upload-keystore.jks',
  'dart-defines.local.json',
  '.sentryclirc',
];

/// Other names that such a file goes by.
const _otherNames = [
  '*.jks',
  '*.keystore',
  '*.p12',
  '*.pfx',
  '*.p8',
  '*dart-defines*.json',
  '*sentry.properties',
];

/// Has no secret in it, which `local_defines_test.dart` checks.
const _template = 'dart-defines.local.example.json';

void main() {
  test('no local config file is in the repository', () {
    expect(
      gitVisibleFilesIn([
        // In any folder, and not only where the app wants it.
        for (final path in _localFiles) '*${path.split('/').last}',
        ..._otherNames,
      ]).toSet(),
      {_template},
      reason:
          'These hold keys or passwords, and git either tracks them or does '
          'not ignore them. If one is yours and local, it needs a name '
          '.gitignore covers. If one was committed, take its keys as public: '
          'docs/local-config.md, "When the scan finds something".',
    );
  });

  // The check above only fires once such a file exists, so on a clean checkout
  // it passes whether or not the rules are there.
  test('git ignores each of them', () {
    final files = [
      ..._localFiles,
      // Without the star each is itself a file name that the rule has to cover.
      for (final name in _otherNames) name.substring(1),
    ];
    final ignored = Process.runSync('git', [
      'check-ignore',
      '--no-index',
      ...files,
    ]);
    expect(
      (ignored.stdout as String).trim().split('\n'),
      files,
      reason: 'git said: ${ignored.stderr}',
    );
  });

  test('docs/local-config.md describes each of them', () {
    final guide = File('docs/local-config.md').readAsStringSync();
    expect([
      for (final path in _localFiles)
        if (!guide.contains('`$path`')) path,
    ], isEmpty);
  });
}
