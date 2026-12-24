// Which texts a screen recording shows: the app's own, and no other.
// `lib/services/telemetry/app_text.dart`, ADR 0013 §6.4.
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/localization/controller.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/telemetry/app_text.dart';
import 'package:qunleashed/services/telemetry/app_text.g.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../tool/app_text.dart';
import 'ratchet.dart';

/// What the code calls [shown]: the last word of every expression it can come
/// to, so `name` for `entry.name`, `name.toUpperCase()` and `name ?? path`.
Iterable<String> _calledBy(Expression? shown) => switch (shown) {
  SimpleIdentifier(:final name) => [name],
  PrefixedIdentifier(:final identifier) => [identifier.name],
  PropertyAccess(:final propertyName) => [propertyName.name],
  MethodInvocation(:final target) => _calledBy(target),
  PostfixExpression(:final operand) => _calledBy(operand),
  ParenthesizedExpression(:final expression) => _calledBy(expression),
  ConditionalExpression(:final thenExpression, :final elseExpression) => [
    ..._calledBy(thenExpression),
    ..._calledBy(elseExpression),
  ],
  BinaryExpression(:final leftOperand, :final rightOperand) => [
    ..._calledBy(leftOperand),
    ..._calledBy(rightOperand),
  ],
  _ => const [],
};

bool _isName(Expression? shown) => _calledBy(shown).any(
  RegExp(
    r'^_?((file|folder|display)?name|(sub)?folder)$',
    caseSensitive: false,
  ).hasMatch,
);

/// A plain `Text`, or a page's title, given somebody's name.
///
/// By how the value is spelled, so not a name passed on as a `title`, or a
/// path's segment.
List<int> _namesShown(CompilationUnit unit, String path) =>
    linesWhere(unit, (node) {
      final arguments = node.argumentList;
      if (isUnqualifiedCall(node, 'Text')) {
        return _isName(arguments.arguments.whereType<Expression>().firstOrNull);
      }
      return isUnqualifiedCall(node, 'QPageAppBar') &&
          namedArgument(arguments, 'titleIsName') == null &&
          _isName(namedArgument(arguments, 'title')?.argumentExpression);
    });

/// Names that are no file's, by file, and why a plain [Text] is right.
const Map<String, int> _others = {
  // A Flipper's.
  'lib/components/appbar.dart': 1,
  'lib/pages/devices/widgets/cards/connect_card.dart': 1,
  // The app's own word for a row.
  'lib/components/info_panel.dart': 1,
  // A catalog app's, its category's, and a firmware's: published names.
  'lib/pages/apps/catalog/detail_page.dart': 2,
  'lib/pages/apps/catalog/widgets/card.dart': 2,
  'lib/pages/apps/catalog/widgets/category_chip.dart': 1,
  'lib/pages/devices/widgets/firmware_card.dart': 1,
  // The public infrared library's.
  'lib/pages/tools/infrared/brands_page.dart': 1,
  'lib/pages/tools/infrared/categories_page.dart': 1,
  'lib/pages/tools/infrared/infrareds_page.dart': 1,
  // The user's pins, under the mask over the whole panel.
  'lib/pages/archive/map/widgets/panel.dart': 2,
};

void main() {
  test('the list of messages is the one in app_en.arb', () {
    expect(
      File(outputPath).readAsStringSync().replaceAll('\r\n', '\n'),
      appTextSource(File(arbPath).readAsStringSync()),
      reason:
          'A message was added, removed or given other placeholders. '
          'Run: dart run tool/app_text.dart',
    );
  });

  group('in every language', () {
    for (final locale in L10n.supportedLocales) {
      test('${locale.languageCode} shows its own', () async {
        SharedPreferences.setMockInitialValues({});
        await QLocaleController.instance.setLocale(locale);
        addTearDown(() => QLocaleController.instance.setLocale(null));
        final l = l10n;
        expect(l.localeName, locale.languageCode);
        final own = AppText();

        final shown = [
          ...constantTexts(l),
          // Some forms exist for 0, 1 or whole millions alone. The rest are
          // not numbers `AppText` tries itself.
          for (final n in [0, 1, 3, 4, 12, 22, 101, 1000000, 2345678]) ...[
            ...numberedTexts(l, n),
            ...pairedTexts(l, n, n + 1),
            ...pairedTexts(l, n + 1, n),
          ],
          l.settingsTitle.toUpperCase(),
          '${l.settingsTitle} · ${l.navApps}',
          'Flibler',
        ];
        expect([
          for (final text in shown)
            if (!own.contains(text)) text,
        ], isEmpty);

        final hidden = [
          '',
          'FFFFFFFFFFFF',
          'FF FF FF FF FF FF',
          '04A1B2C3',
          'office badge.nfc',
          '/ext/nfc/office badge.nfc',
          '433.92 MHz',
          '12 KB',
          '42%',
          '42',
          '50.4501, 30.5234',
          l.commonCopyFailed('office badge.nfc'),
          l.storageClearTitle('Office'),
          '${l.settingsTitle} · office badge.nfc',
          '${l.settingsTitle}: office badge',
        ];
        expect([
          for (final text in hidden)
            if (own.contains(text)) text,
        ], isEmpty);
      });
    }

    test('and the language it changes to', () async {
      SharedPreferences.setMockInitialValues({});
      addTearDown(() => QLocaleController.instance.setLocale(null));
      final own = AppText();
      await QLocaleController.instance.setLocale(const Locale('en'));
      final english = l10n.settingsTitle;
      expect(own.contains(english), isTrue);
      await QLocaleController.instance.setLocale(const Locale('uk'));
      expect(own.contains(l10n.settingsTitle), isTrue);
      expect(own.contains(english), isFalse);
    });
  });

  // There is none today, and one would show every number on every page.
  test('a message that is only a number says nothing of its own', () {
    expect(AppText.shapesOf(['42', '42%', '3 / 7', '3 files']), {'# files'});
  });

  test('a name is seen however it is reached', () {
    const source = '''
void build() {
  Text(entry.name);
  Text(widget.entry.fileName, maxLines: 1);
  Text(_folderName!);
  Text(subFolder.toUpperCase());
  Text(folder.isEmpty ? l10n.navApps : folder);
  Text(alias ?? app.name);
  QPageAppBar(title: widget.fileName);
  QPageAppBar(title: widget.fileName, titleIsName: true);
  SensitiveText(entry.name);
  Text(l10n.navApps);
  Text(username);
}
''';
    expect(_namesShown(parseUnit(source), ''), [2, 3, 4, 5, 6, 7, 8]);
  });

  test('no plain Text or page title is given a name', () {
    final counted = <String, int>{};
    final sites = <String, List<String>>{};
    countAcrossLib((unit, path) {
      final lines = _namesShown(unit, path);
      if (lines.isNotEmpty) {
        counted[path] = lines.length;
        sites[path] = [for (final line in lines) '$path:$line'];
      }
      return lines;
    });
    expectWithinBudget(
      counted: counted,
      budget: _others,
      sites: sites,
      budgetFile: 'test/app_text_test.dart',
      why:
          'A name that is also one of the app\'s own texts would show in a '
          'recording. Use SensitiveText, or titleIsName on a page\'s bar, or '
          'list it in _others and say why not:',
    );
  });
}
