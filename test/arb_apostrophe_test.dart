// A single `'` in a message is not an apostrophe.
//
// `l10n.yaml` sets `use-escaping: true`, and with it `gen-l10n` reads a lone
// `'` as the start of a quoted span: what follows, up to the next `'`, is taken
// literally, and both quotes are dropped. A literal apostrophe is written
// doubled - `compiler''s`. Written once, it disappears from the screen and
// nothing reports it: the file parses, `gen-l10n` succeeds, the analyzer is
// clean. `fliblerFailureCompileHint` shipped as "The compilers messages below
// ... another firmwares API" that way.
//
// The quoting is wanted in two strings, `mapCustomUrlHint` and
// `mapSubdomainsEmpty`, where `'{s}'` shows a URL template's braces instead of
// reading them as a placeholder - and there the quote always sits next to a
// brace. An apostrophe with a letter on each side is never that: it is a word,
// "compiler's" or "l'app". So that is what this refuses, in every language.
//
// What it cannot see is an apostrophe that ends a word, as in "users' files".
// No message has one today. The French translation writes the typographic ’,
// which the escaping leaves alone.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/localization/gen/l10n_generated.dart';

import 'arb.dart';

/// A `'` with a letter on both sides, once every doubled `''` is taken out.
final _wordApostrophe = RegExp(r"(?<=\p{L})'(?=\p{L})", unicode: true);

void main() {
  test('no message writes an apostrophe once', () {
    final files = arbFiles();
    // A glob that stopped matching would pass this in silence.
    expect(files, isNotEmpty);

    final offenders = [
      for (final file in files)
        for (final MapEntry(:key, :value) in arbStrings(file).entries)
          if (_wordApostrophe.hasMatch(value.replaceAll("''", '')))
            '${file.uri.pathSegments.last} $key: $value',
    ];

    expect(
      offenders,
      isEmpty,
      reason:
          "l10n.yaml sets use-escaping, so a single ' starts a quoted span and "
          "is dropped from what the user sees. Write it doubled: ''. In a "
          'translation, fix it in Crowdin, not in the file.',
    );
  });

  test('the doubled form reaches the screen as one apostrophe', () {
    // The other half of the rule: that `''` is what renders as `'`. Through
    // the generated class, because that is the text the user is shown.
    final hint = lookupL10n(const Locale('en')).fliblerFailureCompileHint;
    expect(hint, contains("The compiler's messages"));
    expect(hint, contains("another firmware's API"));
  });
}
