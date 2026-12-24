// The list of the app's own texts, written from the ARB.
//
// A screen recording shows a text only if it is one the app itself says -
// `lib/services/telemetry/app_text.dart` - and the class `flutter gen-l10n`
// writes has no list of its own messages to ask. So this writes one: a call to
// every message that has nothing to fill in, or nothing but numbers. A message
// with a name in it is left out, and stays masked. So a number that says
// something about the user or a tag has to be a `String` in the ARB.
//
// The result is checked in, because `lib/` does not compile without it and
// nothing runs before the compiler here but `gen-l10n`. It holds the names of
// messages and no translation, so it changes with `app_en.arb` alone and a
// Crowdin sync never touches it. `test/app_text_test.dart` fails while it is
// behind, and says to run:
//
//   dart run tool/app_text.dart
import 'dart:convert';
import 'dart:io';

const String arbPath = 'translations/app_en.arb';
const String outputPath = 'lib/services/telemetry/app_text.g.dart';

void main() {
  File(
    outputPath,
  ).writeAsStringSync(appTextSource(File(arbPath).readAsStringSync()));
}

/// The Dart source for the messages in [arb], the English file's contents.
String appTextSource(String arb) {
  final messages = jsonDecode(arb) as Map<String, dynamic>;
  final constant = <String>[], numbered = <String>[], paired = <String>[];
  for (final name in messages.keys.toList()..sort()) {
    if (name.startsWith('@')) continue;
    final about = messages['@$name'] as Map<String, dynamic>?;
    final fields = (about?['placeholders'] as Map<String, dynamic>? ?? {})
        .values
        .cast<Map<String, dynamic>>();
    if (fields.isEmpty) {
      constant.add('l.$name');
    } else if (fields.every((f) => _numeric.contains(f['type']))) {
      final arguments = [
        for (var i = 0; i < fields.length; i++) i.isEven ? 'a' : 'b',
      ];
      (fields.length == 1 ? numbered : paired).add(
        'l.$name(${arguments.join(', ')})',
      );
    }
  }
  String list(List<String> calls) =>
      [for (final call in calls) '  $call,\n'].join();
  return '''
// Written by `dart run tool/app_text.dart` from $arbPath. Do not edit.
// dart format off
import '../localization/l10n.dart';

/// Every message with nothing to fill in.
List<String> constantTexts(L10n l) => [
${list(constant)}];

/// Every message with one number in it, which is [a].
List<String> numberedTexts(L10n l, int a) => [
${list(numbered)}];

/// Every message with more numbers than one, [a] and [b] by turns.
List<String> pairedTexts(L10n l, int a, int b) => [
${list(paired)}];
''';
}

const Set<String> _numeric = {'int', 'num', 'double'};
