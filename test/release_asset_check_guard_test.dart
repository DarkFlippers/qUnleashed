// The publish job is the only one that runs `check_release_assets.sh`, and no
// pull request runs that job. The step takes the whole of `dist/`, so without
// the check a release with a file missing publishes, and every job is green.
// #45.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _name = 'Check that every file of the release is there';

void main() {
  final yaml = File('.github/workflows/auto-release.yml')
      .readAsStringSync()
      .replaceAll('\r\n', '\n');

  /// Where the step named [name] starts, failing the test if there is none.
  int at(String name) {
    final start = yaml.indexOf('\n      - name: $name\n');
    expect(start, isNonNegative, reason: 'no step is named "$name" any more');
    return start;
  }

  test('the publish job checks the files, and a failed check stops it', () {
    final start = at(_name);
    // The next step, or the comment above it, starts at six spaces.
    final end = yaml.indexOf(RegExp(r'\n {6}[-#]'), start + 1);
    final lines = yaml
        .substring(start, end)
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty && !line.startsWith('#'));

    // The whole step, because what would switch the check off is a line more:
    // an `if:`, a `continue-on-error:` or a `|| true`.
    expect(lines, [
      '- name: $_name',
      'env:',
      r'VERSION: ${{ needs.build-android.outputs.asset-version }}',
      r'run: .github/scripts/check_release_assets.sh "$VERSION" dist',
    ]);
  });

  test('before anything acts on the files', () {
    expect(at(_name), greaterThan(at('Resolve release channel')));
    expect(at(_name), lessThan(at('Write SHA256SUMS')));
    expect(at(_name), lessThan(at('Clear the previous dev prerelease')));
    expect(at(_name), lessThan(at('Publish GitHub release')));
  });

  // `actionlint` knows the outputs of a job, and not those of a step that
  // writes them from a script.
  test('the version it is given is the one the files are named after', () {
    expect(
      yaml,
      contains(
        '\n      asset-version: '
        r'${{ steps.version.outputs.asset_version }}'
        '\n',
      ),
    );
    expect(
      File('.github/scripts/derive_version.sh').readAsStringSync(),
      contains(r'"asset_version=$asset_version"'),
    );
  });
}
