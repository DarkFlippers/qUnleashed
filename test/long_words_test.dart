// The app's own words in the narrow places, in every language. #740.
//
// Each of these lost the end of its text, or broke a word in two, in at least
// one translation on a 360 wide phone. `lib/components/fit_text.dart` is how
// most of them are kept whole, and `test/fit_text_test.dart` what it does.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/dialogs/name.dart';
import 'package:qunleashed/components/name_rule.dart';
import 'package:qunleashed/pages/archive/browser/controller.dart';
import 'package:qunleashed/pages/archive/browser/widgets/replace_dialog.dart';
import 'package:qunleashed/services/localization/gen/l10n_generated.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'pump_fresh.dart';
import 'source_files.dart';

const _phone = Size(360, 780);

/// Every text on the screen that lost its end.
List<String> _cut(WidgetTester tester) => [
  for (final text in tester.renderObjectList<RenderParagraph>(
    find.byType(RichText),
  ))
    if (text.didExceedMaxLines) text.text.toPlainText(),
];

Future<void> _open(
  WidgetTester tester,
  Locale locale,
  double scale,
  void Function(BuildContext context) show,
) async {
  await speak(locale);
  await pumpFresh(
    tester,
    window: _phone,
    textScale: scale,
    locale: locale,
    home: Builder(
      builder: (context) =>
          TextButton(onPressed: () => show(context), child: const Text('open')),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final locale in L10n.supportedLocales) {
    final l = lookupL10n(locale);
    group('in ${locale.languageCode}', () {
      testWidgets('the reason a name is refused is whole', (tester) async {
        for (final scale in const [1.0, 1.3]) {
          await _open(
            tester,
            locale,
            scale,
            (context) => QNameDialog.show(
              context,
              title: l.fmRename,
              rule: deviceNameRule,
              initial: 'gate',
            ),
          );
          await tester.enterText(find.byType(TextField), 'gate?one');
          await tester.pumpAndSettle();
          expect(find.textContaining('? " < > |'), findsOneWidget);
          expect(tester.takeException(), isNull);
          expect(_cut(tester), isEmpty);
        }
      });

      testWidgets('so is it where two files have one name', (tester) async {
        for (final scale in const [1.0, 1.3]) {
          await _open(
            tester,
            locale,
            scale,
            (context) => ReplaceFilesDialog.show(
              context,
              destination: '/ext',
              items: 2,
              conflicts: [
                for (final name in const ['gate.sub', 'door.sub'])
                  FileConflict(
                    name: name,
                    size: 10,
                    existingSize: 20,
                    siblings: const {},
                  ),
              ],
            ),
          );
          expect(tester.takeException(), isNull);
          expect(find.text(l.fmConflictIndex(1, 2)), findsOneWidget);
          // The test font is wide, so the dialog scrolls here.
          final rename = find.widgetWithText(TextButton, l.fmRename);
          await tester.ensureVisible(rename);
          await tester.tap(rename);
          await tester.pumpAndSettle();
          await tester.enterText(find.byType(TextField), 'gate?one');
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(_cut(tester), isEmpty);
        }
      });
    });
  }

  // An app bar cuts a title it has no room for, in some language nobody here
  // reads. English has room every time, so nothing but this would notice.
  test('a page title of the app\'s own is in a FitText', () {
    final bare = RegExp(
      r'\bAppBar\([^;]{0,200}?\btitle:\s*(const )?Text\(\s*'
      r'(context\.)?(l10n|strings|l)\.',
    );
    final titled = RegExp(r'\bAppBar\([^;]{0,200}?\btitle:\s*FitText\.line');
    final offenders = <String>[];
    var seen = 0;
    for (final path in dartFilesUnderLib()) {
      final source = File(path).readAsStringSync();
      seen += titled.allMatches(source).length;
      if (bare.hasMatch(source)) offenders.add(path);
    }
    expect(seen, greaterThan(10), reason: 'the pattern finds no titles');
    expect(offenders, isEmpty, reason: 'wrap the title in FitText.line');
  });
}
