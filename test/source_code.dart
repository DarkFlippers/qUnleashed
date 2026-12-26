// Reads this app's sources as text, for the guards on code no pull request job
// compiles - `window_placement_guard_test.dart`,
// `macos_renderer_guard_test.dart` and `ios_folder_picker_guard_test.dart` -
// and on what no test can run, in `notification_icon_test.dart`.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The text of [path], failing the test when there is no such file.
String readSource(String path) {
  final file = File(path);
  expect(
    file.existsSync(),
    isTrue,
    reason: '$path is missing, so this guard checked nothing',
  );
  return file.readAsStringSync();
}

/// [source] without its comments, so that prose naming a call, or a call
/// switched off, cannot stand in for the call: whole-line `//` and `;`
/// comments first, then block comments - `/* */` in C++, Swift and Dart,
/// `{ }` and `(* *)` in the .iss. Over the whole .iss the brace pattern also
/// takes Inno constants like `{app}` and `{#AppExe}`, which no checked key
/// uses. `//` and `;` comments trailing code stay, and a `{` or `/*` in one
/// still opens a block.
String codeOnly(String source, {bool pascal = false}) {
  final blocks = pascal
      ? RegExp(r'\{[^}]*\}|\(\*.*?\*\)', dotAll: true)
      : RegExp(r'/\*.*?\*/', dotAll: true);
  return source
      .split('\n')
      .where((line) {
        final trimmed = line.trimLeft();
        return !trimmed.startsWith('//') && !trimmed.startsWith(';');
      })
      .join('\n')
      .replaceAll(blocks, '');
}

/// The code of a source file, or of one function in it, that names the file
/// in every failure.
class SourceCode {
  SourceCode(this.path, {bool pascal = false})
    : text = codeOnly(readSource(path), pascal: pascal);

  SourceCode._piece(this.path, this.text);

  final String path;
  final String text;

  /// Where [needle] is, failing the test when it is not there.
  int at(String needle, {String? reason}) {
    final at = text.indexOf(needle);
    expect(
      at,
      isNot(-1),
      reason: reason ?? '$path no longer contains `$needle`',
    );
    return at;
  }

  int count(String needle) => needle.allMatches(text).length;

  /// The function [signature] opens, up to the brace that closes its body.
  ///
  /// Counted brace by brace rather than cut at the next `}` that starts a
  /// line: a body emptied to `{}` would otherwise run on into the next
  /// function, and a call found there would pass for its own.
  SourceCode function(String signature) {
    final start = at(signature);
    final open = text.indexOf('{', start);
    expect(open, isNot(-1), reason: 'no body to `$signature` in $path');
    var depth = 0;
    for (var i = open; i < text.length; i++) {
      if (text[i] == '{') depth++;
      if (text[i] == '}' && --depth == 0) {
        return SourceCode._piece(path, text.substring(start, i + 1));
      }
    }
    fail('no end to `$signature` in $path');
  }
}
