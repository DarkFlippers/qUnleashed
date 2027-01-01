// Reads this app's sources as text, for the guards on code no pull request job
// compiles and on what no test can run.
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

/// Fails the test unless the Xcode [project] lists the Runner's [file] in all
/// four places a build needs. No pull request builds it: without one of them, the
/// dev build after the merge is the first to fail.
void expectXcodeBuilds(String file, {required String project}) {
  final text = readSource(project);
  final name = RegExp.escape(file);
  final build = RegExp(
    '([0-9A-F]{24}) /\\* $name in Sources \\*/ = \\{'
    'isa = PBXBuildFile; fileRef = ([0-9A-F]{24}) ',
  ).firstMatch(text)!;
  final [id!, ref!] = build.groups([1, 2]);
  expect(text, contains('$ref /* $file */ = {isa = PBXFileReference;'));

  /// The list called [name] that has `AppDelegate.swift` in it.
  String listed(String isa, String name) =>
      RegExp('isa = $isa;.*?$name = \\((.*?)\\);', dotAll: true)
          .allMatches(text)
          .map((list) => list.group(1)!)
          .singleWhere((list) => list.contains('AppDelegate.swift'));
  expect(listed('PBXGroup', 'children'), contains('$ref /* $file */,'));
  expect(
    listed('PBXSourcesBuildPhase', 'files'),
    contains('$id /* $file in Sources */,'),
  );
}

/// Every meaningful element of a plist, in document order.
///
/// Keys, strings, booleans and the shape of the arrays and dicts around
/// them. Comments are stripped first, so wrapping a declaration in `<!-- -->`
/// reads as the deletion it is rather than leaving the token list unchanged.
///
/// Enough of a reader for these files and no more. A plist parser would mean
/// a new direct dependency: `xml` is in `pubspec.lock` transitively and in
/// no `pubspec.yaml`, so adding it is a lockfile change under
/// `--enforce-lockfile`, for tests alone.
List<String> tokensOf(String path) {
  final text = File(path)
      .readAsStringSync()
      .replaceAll(RegExp(r'<!--.*?-->', dotAll: true), '');
  return RegExp(
    r'<(key|string)>(.*?)</\1>|<(dict|array)>|</(dict|array)>|'
    r'<(true|false|array|dict)/>',
  ).allMatches(text).map((m) {
    if (m.group(1) != null) return '${m.group(1)}:${m.group(2)}';
    if (m.group(3) != null) return '${m.group(3)}[';
    if (m.group(4) != null) return '${m.group(4)}]';
    return '${m.group(5)}/';
  }).toList();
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
