import 'package:flutter/foundation.dart' show visibleForTesting;

import '../localization/l10n.dart';
import 'app_text.g.dart';

/// Which texts on screen are the app's own, for a screen recording to show.
/// ADR 0013 §6.4.
///
/// Every text is masked, because one that shows a file name, a UID or a key
/// looks to the SDK like any other. What tells the app's own apart is that
/// they are written down: a text that is exactly one of the app's messages, in
/// the language it is showing, says nothing about the user. So a new page is
/// legible without anybody marking it, and what nobody thought of is masked.
///
/// A text that is both - a folder called `Settings` - would be shown, so what
/// shows a name uses `SensitiveText`, whose rule comes first.
class AppText {
  /// The names of things the app shows and does not translate.
  static const Set<String> _names = {
    // Where there is nothing to say.
    '—',
    'Aa',
    'All-the-plugins',
    'Development Channel',
    'Discord',
    'Flibler',
    'Flipper Zero',
    'Github',
    'HEX',
    'INSTALL',
    'IRDB',
    'MIFARE Classic',
    'Official',
    'Official firmware',
    'RX',
    'Release Candidate Channel',
    'SDK',
    'Stable Release Channel',
    'TX',
    'TXT',
    'Telegram',
    'Unleashed',
    'firmware',
  };

  /// One for each plural form of every language the app has, and a number each
  /// that `compact` writes with a word.
  static const List<int> _samples = [0, 1, 2, 5, 11, 21, 1000, 1000000];

  /// A number as a message writes one: `3`, `1,234`, `1 234`, `1.2`.
  static final RegExp _number = RegExp('\\d+(?:[.,\u00A0\u202F]\\d+)*');
  static final RegExp _letter = RegExp(r'\p{L}', unicode: true);

  String? _locale;
  Set<String> _texts = const {};

  /// The messages with numbers in them, each number a `#`.
  Set<String> _shapes = const {};
  int _longest = 0;

  /// Whether [text] is the app's own: one of its messages, with any numbers in
  /// it, or several with a dot between.
  bool contains(String text) {
    final l10n = l10nGlobal;
    if (l10n.localeName != _locale) _read(l10n);
    // A dump is a text too, and is not worth looking through.
    if (text.length > 2 * _longest) return false;
    return _isMessage(text) || text.split(' · ').every(_isMessage);
  }

  bool _isMessage(String text) =>
      _texts.contains(text) || _shapes.contains(_shape(text));

  void _read(L10n l10n) {
    final numbered = {
      for (final a in _samples) ...[
        ...numberedTexts(l10n, a),
        for (final b in _samples) ...pairedTexts(l10n, a, b),
      ],
    };
    _texts = _withCapitals(l10n, {...constantTexts(l10n), ..._names});
    _shapes = _withCapitals(l10n, shapesOf(numbered));
    _longest = _texts
        .followedBy(_shapes)
        .fold(0, (most, text) => text.length > most ? text.length : most);
    _locale = l10n.localeName;
  }

  /// What [texts] look like with any numbers. One without a letter is left out:
  /// a message that is nothing but a number would vouch for everybody's.
  @visibleForTesting
  static Set<String> shapesOf(Iterable<String> texts) => {
    for (final text in texts)
      if (_shape(text) case final shape when shape.contains(_letter)) shape,
  };

  static String _shape(String text) => text.replaceAll(_number, '#');

  /// [texts] and each of them in capitals, as a table's head and a card's
  /// labels are.
  static Set<String> _withCapitals(L10n l10n, Set<String> texts) => {
    ...texts,
    for (final text in texts) l10n.capitals(text),
  };
}
