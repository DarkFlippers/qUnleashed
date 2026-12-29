// Only the publish job runs `check_release_assets.sh` on the real files, and no
// pull request runs that job. It publishes the whole of `dist/`, so without the
// check a release with a file missing goes out, and every job is green. #45.
import 'package:flutter_test/flutter_test.dart';

import 'source_code.dart';

const _name = 'Check that every file of the release is there';

void main() {
  late final yaml = readSource('.github/workflows/auto-release.yml');

  /// Where the step named [name] starts, failing the test if there is none.
  int at(String name) {
    final start = yaml.indexOf('\n      - name: $name\n');
    expect(start, isNonNegative, reason: 'no step is named "$name" any more');
    return start;
  }

  // The whole step up to the blank line, because what would switch the check
  // off is a line more: an `if:`, a `continue-on-error:` or a `|| true`.
  test('the publish job checks the files, and a failed check stops it', () {
    const step =
        '\n      - name: $_name\n'
        '        env:\n'
        r'          VERSION: ${{ needs.build-android.outputs.asset-version }}'
        '\n'
        r'        run: .github/scripts/check_release_assets.sh "$VERSION" dist'
        '\n\n';
    expect(yaml.contains(step), isTrue, reason: 'the step is not:\n$step');
  });

  test('before anything acts on the files', () {
    expect(at(_name), greaterThan(at('Resolve release channel')));
    expect(at(_name), lessThan(at('Write SHA256SUMS')));
    expect(at(_name), lessThan(at('Clear the previous dev prerelease')));
    expect(at(_name), lessThan(at('Publish GitHub release')));
  });

  // A pattern that matches nothing does not stop the publish step.
  test('what it publishes is all of the checked files, and their sums', () {
    const sums =
        '\n      - name: Write SHA256SUMS\n'
        '        run: .github/scripts/checksums.sh dist\n\n';
    expect(yaml.contains(sums), isTrue, reason: 'the step is not:\n$sums');
    expect(
      yaml.substring(at('Publish GitHub release')),
      contains('\n          files: dist/*\n'),
    );
  });

  // `actionlint` knows the outputs of a job, and not those of a step that
  // writes them from a script.
  test('the version it is given is the one the files are named after', () {
    const output =
        '\n      asset-version: '
        r'${{ steps.version.outputs.asset_version }}'
        '\n';
    expect(yaml.contains(output), isTrue, reason: 'the output is not:$output');
  });
}
