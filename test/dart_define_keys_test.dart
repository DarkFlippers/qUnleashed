// Ties the define keys the build passes to the ones the app reads.
//
// No other suite can see this seam. `derive_version_test.sh` pins what the
// script writes, so it goes red when a key is renamed there - but not when the
// app starts reading another one, and no Dart test can, because a define cannot
// be set from one. The build is then green and the app runs on its default: a
// release that reports a `local` channel and no commit, sends nothing to
// Sentry, or has no basemap key.
//
// A source-reading test rather than an integration one, in the style of the
// other guards in `test/`: the thing being asserted is that two sides agree
// about a string, and that is checkable without building anything.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'source_files.dart';

/// Every `String.fromEnvironment('QU_...')` in [source].
///
/// A regex and not the analyzer, unlike the ratchets: the subject is a string
/// literal in a const context, there is no scope to resolve, and the shell side
/// has to be read with a regex regardless.
Iterable<String> keysRead(String source) =>
    RegExp(r"""String\.fromEnvironment\(\s*['"](QU_\w+)['"]""")
        .allMatches(source)
        .map((m) => m.group(1)!);

/// Every `define QU_... value` call in [source].
Iterable<String> keysPassed(String source) => RegExp(
  r'^ *define (QU_\w+) ',
  multiLine: true,
).allMatches(source).map((m) => m.group(1)!);

void main() {
  const script = '.github/scripts/derive_version.sh';

  test('the app reads the defines the build passes, and no others', () {
    final read = {
      for (final path in dartFilesUnderLib())
        ...keysRead(File(path).readAsStringSync()),
    };
    final passed = keysPassed(File(script).readAsStringSync()).toSet();

    // Two empty sets are equal, so a changed call shape or a broken regex has
    // to be a red test rather than a silent green one.
    expect(passed, isNotEmpty, reason: 'found no define calls in $script');

    expect(
      read,
      passed,
      reason:
          'A key the app reads and $script never passes is its default in '
          'every build. A key it passes and nothing reads was renamed in one '
          'place only, or is not needed.',
    );
  });
}
