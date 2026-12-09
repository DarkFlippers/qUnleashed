// The Crowdin sync's pull request runs CI only because the sync opens it as a
// GitHub App (#599).
//
// Opened or pushed with the job's own GITHUB_TOKEN, it ran no CI at all until
// GitHub's change of 2026-06-11, and since then its runs wait for a maintainer
// to approve them - and a pull request merged first leaves them expired with
// no jobs, which is how #595 merged with no CI job run against it. Undone,
// that is silent only if this job's token is made writable again: the sync
// then goes on working and the pull request's CI quietly goes back to
// waiting for an approval. So it is held here.
//
// Three things carry it. The Crowdin action opens the pull request with the
// GH_TOKEN it is handed, or GITHUB_TOKEN when there is none; its push goes
// out with the token checkout left in the git config; and the job's own token
// is read-only, so a step moved back onto it fails to open its pull request
// instead of opening one that waits.
//
// Matched on lines with comments dropped, or anchored where a comment cannot
// match, because the comments in this workflow name these tokens too -
// `arb_locale_guard_test.dart` has the case where prose satisfied an
// assertion about a step that had been deleted.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _sync = '.github/workflows/crowdin-rx.yml';
const _appToken = r'${{ steps.app.outputs.token }}';

/// The non-comment lines of [yaml]'s step named [name], trimmed.
List<String> _step(String yaml, String name) {
  final marker = '- name: $name';
  expect(yaml, contains(marker), reason: 'no step is named "$name" any more');
  final start = yaml.indexOf(marker);
  // A step's own lines sit deeper than six spaces; the next step, or the
  // comment above it, starts at six.
  final end = yaml.indexOf(RegExp(r'\n {6}[-#]'), start + marker.length);
  return yaml
      .substring(start, end < 0 ? yaml.length : end)
      .split('\n')
      .map((line) => line.trim())
      .where((line) => !line.startsWith('#'))
      .toList();
}

void main() {
  final yaml = File(_sync).readAsStringSync();

  test('the sync mints the App token before checking out', () {
    final mint = _step(yaml, "Mint the App's token");
    expect(mint, contains('id: app'), reason: 'the steps below read steps.app');
    expect(
      mint.any(
        (line) => line.startsWith('uses: actions/create-github-app-token@'),
      ),
      isTrue,
      reason: 'nothing mints the token the steps below are handed',
    );
    // Named first, so that a renamed checkout fails as a missing step rather
    // than as an indexOf of -1 that reads as the wrong order.
    _step(yaml, 'Check out repository');
    expect(
      yaml.indexOf("- name: Mint the App's token"),
      lessThan(yaml.indexOf('- name: Check out repository')),
      reason: 'a step reads steps.app before the step that sets it has run',
    );
  });

  test('the Crowdin action opens the pull request as the App', () {
    // Either name, as long as every one is the App's: the action takes
    // GH_TOKEN over GITHUB_TOKEN, and its own App example sets GH_TOKEN.
    final tokens = _step(yaml, 'Download translations')
        .where((line) => RegExp('^(GH_TOKEN|GITHUB_TOKEN):').hasMatch(line))
        .toList();
    expect(tokens, isNotEmpty, reason: 'the Crowdin action is handed no token');
    expect(
      tokens,
      everyElement(endsWith(': $_appToken')),
      reason:
          "the pull request is opened with another token: this job's own "
          'cannot open it at all, and made writable it would open one whose '
          'CI waits for an approval',
    );
    expect(
      RegExp(r'^(?: {2}| {6})GH_TOKEN:', multiLine: true).hasMatch(yaml),
      isFalse,
      reason:
          'a GH_TOKEN set for the whole workflow or job reaches the Crowdin '
          'container too, and the action prefers it to GITHUB_TOKEN',
    );
  });

  test('checkout hands the push the App token, not its own', () {
    expect(
      _step(yaml, 'Check out repository'),
      contains('token: $_appToken'),
      reason:
          "checkout's token is what git sends on the Crowdin push, and this "
          "job's own is read-only",
    );
  });

  test("nothing writes with the job's own token", () {
    final permissions = RegExp(
      r'^permissions:\n((?:  .*\n)+)',
      multiLine: true,
    ).firstMatch(yaml);
    expect(permissions, isNotNull, reason: 'the workflow sets no permissions');
    expect(
      permissions!.group(1)!.split('\n').map((line) => line.trim()),
      containsAll(['contents: read', 'pull-requests: read']),
      reason:
          'a step moved back onto GITHUB_TOKEN opens a pull request whose CI '
          'waits for an approval, and nothing turns red',
    );
    expect(
      RegExp(r'^ {4}permissions:', multiLine: true).hasMatch(yaml),
      isFalse,
      reason: 'a job-level permissions block replaces the one checked above',
    );
    expect(
      _step(yaml, 'Refresh the pull request'),
      contains('GH_TOKEN: $_appToken'),
      reason: 'the body is written with a token that can no longer write it',
    );
  });
}
