import 'gen/l10n_generated.dart';

/// A label in capitals or within a sentence, in the language it is written in.
///
/// Dart's `toUpperCase` knows no language, and Turkish has two letters for
/// every other language's `i`: `i` with a dot, whose capital keeps it, and `ı`
/// without. So a label goes through these, and hex digits, keys and file
/// extensions keep the plain `toUpperCase`. #740.
extension L10nCapitals on L10n {
  String capitals(String text) => capitalsIn(localeName, text);
  String midSentence(String text) => midSentenceIn(localeName, text);
}

/// [text] in capitals, as [language] writes them.
///
/// Apart from [L10nCapitals], because a language is checked before its
/// translation exists to ask.
String capitalsIn(String language, String text) => language == 'tr'
    ? text.splitMapJoin(
        _names,
        onMatch: (name) => name[0]!.toUpperCase(),
        onNonMatch: (words) => words.replaceAll('i', 'İ').toUpperCase(),
      )
    : text.toUpperCase();

/// [text], a label of its own, as [language] writes it within a sentence.
///
/// German nouns keep their capital, and a Turkish `I` has no dot to gain.
String midSentenceIn(String language, String text) => switch (language) {
  'de' => text,
  'tr' => text.replaceAll('I', 'ı').replaceAll('İ', 'i').toLowerCase(),
  _ => text.toLowerCase(),
};

/// What a label may hold that is no Turkish word: names, and the Flipper's own
/// storage. FLIPPER, not FLİPPER, though an ending after it is Turkish.
final RegExp _names = RegExp(
  'flipper|github|ibutton|iphone|javascript|mifare classic|winusb|wi-fi|/int',
  caseSensitive: false,
);
