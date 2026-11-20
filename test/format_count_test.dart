import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/apps/catalog/widgets/card.dart';

/// A download count, abbreviated in the language the app is shown in.
///
/// It used to append K, M and B whatever the language, so a Russian or German
/// card read an English abbreviation next to its own words.
void main() {
  test('English abbreviates with K and M', () {
    const en = Locale('en');
    expect(formatCount(999, en), '999');
    expect(formatCount(1234, en), '1.2K');
    expect(formatCount(12345, en), '12K');
    expect(formatCount(9999, en), '10K');
    expect(formatCount(123456, en), '123K');
    expect(formatCount(2500000, en), '2.5M');
  });

  test('another language writes its own form, not K', () {
    expect(formatCount(1234, const Locale('ru')), '1,2\u00a0тыс.');
    expect(formatCount(1234567, const Locale('ru')), '1,2\u00a0млн');
    // German abbreviates from a million, and with its own word. Both put a
    // no-break space between the figure and the word.
    expect(formatCount(1234, const Locale('de')), '1234');
    expect(formatCount(1234567, const Locale('de')), '1,2\u00a0Mio.');
  });

  test('a locale intl does not know falls back to English', () {
    expect(formatCount(1234, const Locale('zz')), '1.2K');
  });
}
