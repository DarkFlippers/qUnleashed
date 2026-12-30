// The defines template holds no secret, and a copy of it takes no default away
// from a build. `local_config_test.dart` keeps the filled-in copy out of the
// repository.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'source_files.dart';

void main() {
  const template = 'dart-defines.local.example.json';

  // The template is the committed one, so it is the one that can leak. Default
  // deny: any value that is not on the list below fails, so a secret key added
  // later is covered without anyone remembering to cover it.
  //
  // Empty strings rather than placeholder text, because a placeholder is a
  // thing somebody might take for a real value and leave in place.
  test('the template carries no values', () {
    const allowFilled = {
      'QU_CHANNEL': 'local',
      'QLOG': 'true',
      'QLOG_LEVEL': 'trace',
    };

    final decoded =
        jsonDecode(File(template).readAsStringSync()) as Map<String, dynamic>;

    final filled = [
      for (final entry in decoded.entries)
        if (!entry.key.startsWith('_') && // the self-documenting comments
            entry.value is String &&
            (entry.value as String).isNotEmpty &&
            entry.value != allowFilled[entry.key])
          '${entry.key}=${entry.value}',
    ];

    expect(
      filled,
      isEmpty,
      reason:
          'The committed template has a value in it. Every secret key must be '
          'an empty string, so that copying the file cannot carry somebody '
          "else's credential into a build.",
    );
  });

  // An empty define is still a define, so it replaces a `defaultValue`. Whoever
  // copied the template and filled in one key lost the build server's address
  // that way. #797.
  test('no empty key in the template replaces a default', () {
    final decoded =
        jsonDecode(File(template).readAsStringSync()) as Map<String, dynamic>;
    final withDefault = {
      for (final path in dartFilesUnderLib())
        for (final match in RegExp(
          r"""fromEnvironment\(\s*['"](\w+)['"],\s*defaultValue:""",
        ).allMatches(File(path).readAsStringSync()))
          match.group(1)!,
    };

    // The channel has one, so a pattern that finds nothing is a broken pattern.
    expect(withDefault, contains('QU_CHANNEL'));
    expect(
      withDefault.where((key) => decoded[key] == ''),
      isEmpty,
      reason:
          'A local build made with the template gets an empty value for these '
          'and not the default. Read the define without a defaultValue, and '
          'take the default when it is empty.',
    );
  });
}
