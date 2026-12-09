// An undoubled `'` in a message is never an apostrophe.
//
// `l10n.yaml` sets `use-escaping: true`, and with it `gen-l10n` treats every
// undoubled `'` as a quote - stricter than ICU, which quotes only before a
// syntax character. What follows it, up to the next `'`, is taken literally,
// and both quotes are dropped. A literal apostrophe is written doubled:
// `compiler''s`. That `''` reaches the screen as one `'` is held against
// `gen-l10n` itself by "the generator unescapes exactly as gen-l10n does" in
// `widget_strings_guard_test.dart`, through the witnesses there that carry one.
//
// One undoubled `'` has no partner, and `gen-l10n` fails on it ("Unmatched
// single quotes"), so that mistake cannot get far. Two in one message pair up,
// and then nothing reports it: the file parses, `gen-l10n` succeeds, the
// analyzer is clean, both apostrophes are gone from the screen, and a
// placeholder between them prints as a raw `{name}`. `fliblerFailureCompileHint`
// reached a dev build as "The compilers messages below ... another firmwares
// API" that way (#597).
//
// So the rule is exact rather than a guess at what looks like a word: once
// every `''` is taken out, no `'` may be left, except the spans
// `_templateSpan` matches in the keys `_quotesOnPurpose` names.
//
// A translation is where this mistake is likeliest, and `ci.yml` sees one only
// after it merges: the CI run the Crowdin sync's pull request triggers waits
// for a hand approval, and #595 merged without one. So `crowdin-rx.yml` runs
// this file too, against the translations it is about to propose, and puts
// what it finds in the pull request body (#599). The last two tests keep that
// call wired in.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'arb.dart';

/// The keys that quote on purpose: they show URL template tokens such as
/// `{s}` as braces instead of reading them as placeholders.
const _quotesOnPurpose = {'mapCustomUrlHint', 'mapSubdomainsEmpty'};

/// A quoted URL template - `'{s}'`, `'{z}/{x}/{y}'` - the only thing those
/// keys may quote.
final _templateSpan = RegExp(r"'\{\w+\}(?:/\{\w+\})*'");

/// Whether `gen-l10n` would read a quote in [message] that is not meant.
bool _hasStrayQuote(String key, String message) {
  var rest = message.replaceAll("''", '');
  if (_quotesOnPurpose.contains(key)) {
    rest = rest.replaceAll(_templateSpan, '');
  }
  return rest.contains("'");
}

void main() {
  test('the rule refuses what gen-l10n would swallow', () {
    // On known strings, so that a rule which stopped matching anything cannot
    // pass the next test on clean files.
    const swallowed = [
      "The compiler's messages and another firmware's API",
      "{device}'s log and {device}'s storage",
      "Delete '{name}' from this computer?",
      "The users' files and the admins' keys",
      "the 90's and the 2000's",
      "a'''b'''c",
    ];
    for (final message in swallowed) {
      expect(_hasStrayQuote('k', message), isTrue, reason: message);
    }
    // A key that quotes on purpose may quote only a template.
    expect(
      _hasStrayQuote('mapSubdomainsEmpty', "None, '{s}' stays l'URL's"),
      isTrue,
    );
  });

  test('no message has a quote gen-l10n would swallow', () {
    final files = arbFiles();
    // A glob that stopped matching would pass this in silence.
    expect(files, isNotEmpty);
    expect(
      arbStrings(File('$kArbDir/app_en.arb')).keys,
      containsAll(_quotesOnPurpose),
      reason:
          'a key in _quotesOnPurpose that no longer exists would exempt '
          'whichever key takes its name next',
    );

    final offenders = [
      for (final file in files)
        for (final MapEntry(:key, :value) in arbStrings(file).entries)
          if (_hasStrayQuote(key, value))
            '${file.uri.pathSegments.last} $key: $value',
    ];

    expect(
      offenders,
      isEmpty,
      reason:
          "l10n.yaml sets use-escaping, so an undoubled ' is a quote and is "
          "dropped from what the user sees. Write an apostrophe doubled: ''. "
          'In a translation, fix it in Crowdin, not in the file.',
    );
  });

  const sync = '.github/workflows/crowdin-rx.yml';
  const checkStep = 'Check no translation loses an apostrophe';

  /// The step of [yaml] named [name], up to the next one.
  String stepNamed(String yaml, String name) {
    final marker = '- name: $name';
    expect(yaml, contains(marker), reason: 'no step is named "$name" any more');
    final start = yaml.indexOf(marker);
    final end = yaml.indexOf('\n      - name:', start);
    return yaml.substring(start, end < 0 ? yaml.length : end);
  }

  // Matched on the line that makes the call rather than on this file's name,
  // which the finding's own message carries too: an assertion on the name
  // stays green with the call deleted. `arb_locale_guard_test.dart` guards the
  // locale check the same way.
  final syncCall = RegExp(
    r'^[ \t]*flutter test --no-pub test/arb_apostrophe_test\.dart',
    multiLine: true,
  );

  test('the Crowdin sync runs this on what it is about to merge', () {
    final yaml = File(sync).readAsStringSync();
    final called = syncCall.firstMatch(yaml);
    expect(
      called,
      isNotNull,
      reason:
          'a translation is checked only after it merges and turns main red',
    );
    const overlay = 'git checkout FETCH_HEAD -- translations';
    expect(yaml, contains(overlay), reason: 'the overlay step is gone');
    expect(
      yaml.indexOf(overlay),
      lessThan(called!.start),
      reason: "it has to read the pull request's translations, not main's",
    );
    // The overlay takes a language dropped on Crowdin off disk and leaves it
    // in the index, and `arbFiles()` asks the index.
    expect(
      stepNamed(yaml, checkStep),
      stringContainsInOrder([
        'git add -A -- translations',
        'flutter test --no-pub',
      ]),
      reason:
          'a dropped language is listed but gone, the test fails opening it, '
          'and the pull request is told about an apostrophe',
    );
  });

  test('the Crowdin sync reports what it finds, even when analyze fails', () {
    final yaml = File(sync).readAsStringSync();
    expect(
      yaml,
      stringContainsInOrder([
        r'> "${RUNNER_TEMP}/apostrophe-finding.md"',
        r'if [ -f "${RUNNER_TEMP}/apostrophe-finding.md" ]; then',
      ]),
      reason:
          'the finding is written and never read, or read and never written - '
          'either way it reports to nobody',
    );

    final gate = stepNamed(yaml, checkStep).split('run: |').first;
    expect(
      gate,
      contains('!cancelled()'),
      reason:
          'a bare if: is ANDed with success(), so a failed analyze skips it',
    );
    // `!cancelled()` alone would also run it when pub get never did, or when
    // the overlay failed - against main's translations, which pass.
    expect(
      gate,
      contains("steps.build.outputs.resolved == 'true'"),
      reason: "it can pass on main's translations and call them the branch's",
    );
    // And `resolved` has to mean that pub get succeeded: set anywhere else,
    // the check never runs, or runs with no packages and no generated l10n
    // and blames an apostrophe for the failure.
    expect(
      stepNamed(yaml, 'Build the translations'),
      stringContainsInOrder([
        'flutter pub get --enforce-lockfile',
        r'if [ "$status" -eq 0 ]; then',
        r'echo "resolved=true" >> "$GITHUB_OUTPUT"',
        'flutter analyze',
      ]),
      reason: 'resolved is set somewhere that does not mean pub get resolved',
    );
  });
}
