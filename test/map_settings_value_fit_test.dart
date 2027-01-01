import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/archive/map/data/settings.dart';
import 'package:qunleashed/pages/option/pages/map.dart';
import 'package:qunleashed/services/localization/gen/l10n_generated.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'pump_fresh.dart';

/// That a map setting's value is drawn whole, however long. A value cut to one
/// line is #425's problem: two tile URLs on one server share a prefix, and
/// once both are cut they read as the same one. #472.
///
/// A custom tile URL is the long value a user can actually reach. It is shown
/// twice - under the provider it belongs to, and as the template's own row -
/// and both were cut.
void main() {
  const url =
      'https://tiles.a-long-self-hosted-server.example.org/styles/basic/'
      '{z}/{x}/{y}@2x.png';

  setUp(() {
    SharedPreferences.setMockInitialValues(const {
      'map.tiles.provider': 'custom',
      'map.tiles.custom.url': url,
    });
    // A singleton that memoises its load: without this it would serve the
    // store an earlier test read.
    MapSettings.instance.reset();
  });
  tearDown(MapSettings.instance.reset);

  for (final locale in L10n.supportedLocales) {
    testWidgets('a long tile URL is drawn whole, wherever it is shown, '
        'in ${locale.languageCode}', (tester) async {
      await speak(locale);
      await pumpFresh(
        tester,
        window: const Size(360, 2000),
        locale: locale,
        home: const MapSettingsPage(),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // One text the page reads for itself, and one from the global `l10n`.
      final l = lookupL10n(locale);
      expect(find.text(l.mapGroupColors), findsWidgets);
      expect(find.text(l.mapAppearanceLight), findsWidgets);

      final shown = find.text(url);
      // Under the custom provider, and as the template's row. Two, so that the
      // assertions below cannot pass on a page that showed neither.
      expect(shown, findsNWidgets(2));
      for (final paragraph in tester.renderObjectList<RenderParagraph>(shown)) {
        expect(paragraph.didExceedMaxLines, isFalse);
        // More than one line: the URL is far wider than a 360 phone, so a
        // paragraph on one line would be one that clipped it some other way.
        final lines = paragraph
            .getBoxesForSelection(
              const TextSelection(baseOffset: 0, extentOffset: url.length),
            )
            .map((box) => box.top)
            .toSet();
        expect(lines.length, greaterThan(1));
      }
    });
  }
}
