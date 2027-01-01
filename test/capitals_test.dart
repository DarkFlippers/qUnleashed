// Labels in capitals follow the language they are written in.
// `lib/services/localization/capitals.dart`, #740.
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/localization/capitals.dart';
import 'package:qunleashed/services/localization/gen/l10n_generated.dart';

import 'ratchet.dart';

/// The calls of `toUpperCase` in what a widget is given to show: a `Text`'s
/// first argument, or a `text:`. The digits of a number are no label.
///
/// By how the code is spelled, so not one put in a variable first.
List<int> _plainCapitals(CompilationUnit unit, String path) =>
    linesWhere(unit, (node) {
      if (node.methodName.name != 'toUpperCase') return false;
      if (node.target case MethodInvocation(:final methodName)
          when methodName.name == 'toRadixString') {
        return false;
      }
      return switch (node.parent) {
        NamedArgument(:final name) => name.lexeme == 'text',
        ArgumentList(parent: final MethodInvocation call) => isUnqualifiedCall(
          call,
          'Text',
        ),
        _ => false,
      };
    });

void main() {
  test('Turkish keeps the dot of an i, and its ı has none', () {
    expect(capitalsIn('tr', 'Değiştirilme'), 'DEĞİŞTİRİLME');
    expect(capitalsIn('tr', 'Ayarları aç'), 'AYARLARI AÇ');
  });

  test('a name in a Turkish label is English, and its ending is not', () {
    expect(
      capitalsIn('tr', "Flipper'i Wi-Fi ile güncelle"),
      "FLIPPER'İ WI-FI İLE GÜNCELLE",
    );
  });

  test('the Flipper\'s storage is no Turkish word', () {
    expect(capitalsIn('tr', '/int'), '/INT');
  });

  test('within a sentence, a German noun keeps its capital', () {
    expect(midSentenceIn('de', 'Entwicklung'), 'Entwicklung');
    expect(midSentenceIn('en', 'Development'), 'development');
    expect(midSentenceIn('tr', 'Işık İzni'), 'ışık izni');
  });

  test('every language the app has is as toUpperCase has it', () {
    for (final locale in L10n.supportedLocales) {
      if (locale == const Locale('tr')) continue;
      final l = lookupL10n(locale);
      for (final label in [l.fwuLabelInstall, l.colModified, 'Flipper i ı']) {
        expect(l.capitals(label), label.toUpperCase());
      }
    }
  });

  test('a plain toUpperCase on a label is seen', () {
    const source = '''
void build() {
  Text(label.toUpperCase());
  Text(l10n.navApps.toUpperCase(), maxLines: 1);
  ProgressButton(text: state.label.toUpperCase());
  Text(byte.toRadixString(16).toUpperCase());
  Text(l10n.capitals(label));
  save(key.toUpperCase());
}
''';
    expect(_plainCapitals(parseUnit(source), ''), [2, 3, 4]);
  });

  test('no label takes a plain toUpperCase', () {
    final (:counted, :sites) = countAcrossLib(_plainCapitals);
    expect(
      counted,
      isEmpty,
      reason:
          'toUpperCase turns a Turkish "i" into "I". '
          'Use l10n.capitals: ${sites.values.expand((s) => s).join(', ')}',
    );
  });
}
