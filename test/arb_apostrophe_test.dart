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
// A translation is where this mistake is likeliest. Since #599 the Crowdin
// sync's pull request runs `ci.yml` like any other, so this fails there -
// before that its CI waited for a hand approval, and #595 merged without one.
// No check is required on `main`, so it holds a merge only for someone who
// waits for it. It is fixed in Crowdin, since the file is not ours to edit.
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
}
