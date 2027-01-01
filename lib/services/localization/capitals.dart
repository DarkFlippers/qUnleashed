import 'gen/l10n_generated.dart';

/// Capitals for a label, in the language it is written in.
///
/// Dart's `toUpperCase` knows no language, and Turkish has two letters for
/// every other language's `i`: `i` with a dot, whose capital keeps it, and `ı`
/// without. So a label goes through this, and hex digits, keys and file
/// extensions keep the plain `toUpperCase`. #740.
extension L10nCapitals on L10n {
  String capitals(String text) => capitalsIn(localeName, text);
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

/// Names with an `i` in them that the messages use. They are English in every
/// language: FLIPPER, not FLİPPER. An ending after one is not.
final RegExp _names = RegExp(
  'flipper|github|ibutton|iphone|javascript|mifare|winusb|wi-fi',
  caseSensitive: false,
);
