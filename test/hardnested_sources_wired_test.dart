import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'native_sources.dart';
import 'source_files.dart';

/// Every C source of a native library is named in both of its build lists.
///
/// There are two per library, both hand-maintained, and a file has to be in
/// each: the CMake target that Windows, Linux and Android build, and the Apple
/// unity translation unit, which lists its sources by hand because a podspec
/// cannot reference files outside its own tree.
///
/// Adding `hardnested_bf_dispatch.c` and forgetting the second one is not
/// hypothetical - it is what happened, and the only thing that caught it was a
/// macOS build on CI, on a machine most contributors do not have. The failure
/// is a link error naming a symbol rather than the file nobody added, and it
/// arrives minutes later on a different platform than the one being worked on.
///
/// A source-text guard rather than a behavioural test, in the shape of
/// `ffi_export_test.dart`: it runs on any machine, needs nothing built, and
/// fails in the same second as the omission.
///
/// It covers every library that has an `apple/` directory, so a new one needs no
/// edit here.
void main() {
  /// In neither list, because the app does not ship them.
  const notShipped = {
    // Compiled by .github/scripts/check_faaccrack_engine.sh, with its own `main`.
    'faaccrack_abi_probe.c',
    // The desktop front end: .github/scripts/check_ulcbrute_engine.sh, or by hand.
    'ulcbrute_cli.c',
    // Known answers, run by .github/scripts/check_mfkey32_engine.sh.
    'nested_kat.c',
  };

  String nameOf(String path) => path.split('/').last;

  final libraries = [
    for (final entry in Directory(cppDir).listSync())
      if (Directory('${entry.path}/apple').existsSync())
        entry.path.replaceAll(r'\', '/'),
  ];

  test('the libraries are found', () => expect(libraries, isNotEmpty));

  for (final dir in libraries) {
    final pod = '$dir/apple/qunleashed_${nameOf(dir)}';
    final unity = '${pod}_unity.c';

    group(nameOf(dir), () {
      test('the pod compiles the unity file', () {
        expect(
          RegExp(r"^ *s\.source_files *= *'(.*)'$", multiLine: true)
              .allMatches(File('$pod.podspec').readAsStringSync())
              .map((match) => match[1]),
          [nameOf(unity)],
        );
      });

      test('the two build lists agree with what is on disk', () {
        final cmake = {
          for (final line in File('$dir/CMakeLists.txt').readAsLinesSync())
            // A source that only a comment names is not built.
            for (final match in RegExp(
              r'\w+\.c\b',
            ).allMatches(line.split('#').first))
              match[0]!,
        };
        final apple = {
          for (final line in File(unity).readAsLinesSync())
            if (RegExp(r'^#include ".*?(\w+\.c)"$').firstMatch(line)
                case final match?)
              match[1]!,
        };
        const reason =
            'a C source that is missing from a list is not compiled on that '
            'platform, and the symptom is a link error somewhere else';
        // Also what holds the sources a library takes from another directory.
        expect(apple, unorderedEquals(cmake), reason: reason);
        expect(
          apple,
          containsAll(
            gitVisibleFiles('$dir/*.c')
                .where((path) => path != unity)
                .map(nameOf)
                .where((name) => !notShipped.contains(name)),
          ),
          reason: reason,
        );
      });
    });
  }
}
