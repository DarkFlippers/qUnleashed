import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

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
/// Parameterised over the libraries rather than copied, because each has the
/// identical two-list problem and a second copy of this file would drift from
/// the first.
typedef NativeLibrary = ({
  String name,
  String dir,
  String unity,

  /// Another directory whose every source the library compiles.
  String? vendored,

  /// Files that are `.c` but deliberately in neither list: the unity file,
  /// which *is* the Apple list, and anything the app does not ship.
  Set<String> notBuilt,
});

const _libraries = <NativeLibrary>[
  (
    name: 'mfkey32',
    dir: 'lib/modules/cpp/mfkey32',
    unity: 'lib/modules/cpp/mfkey32/apple/qunleashed_mfkey32_unity.c',
    vendored: 'lib/modules/cpp/nfc-tools/mfkey32v2/crapto1',
    notBuilt: {'qunleashed_mfkey32_unity.c'},
  ),
  (
    name: 'hardnested',
    dir: 'lib/modules/cpp/hardnested',
    unity: 'lib/modules/cpp/hardnested/apple/qunleashed_hardnested_unity.c',
    vendored: null,
    notBuilt: {'qunleashed_hardnested_unity.c'},
  ),
  (
    name: 'faaccrack',
    dir: 'lib/modules/cpp/faaccrack',
    unity: 'lib/modules/cpp/faaccrack/apple/qunleashed_faaccrack_unity.c',
    vendored: null,
    // The probe is compiled by .github/scripts/check_faaccrack_engine.sh, never
    // into the shipped library - it carries its own `main`.
    notBuilt: {'qunleashed_faaccrack_unity.c', 'faaccrack_abi_probe.c'},
  ),
  (
    name: 'ulcbrute',
    dir: 'lib/modules/cpp/ulcbrute',
    unity: 'lib/modules/cpp/ulcbrute/apple/qunleashed_ulcbrute_unity.c',
    vendored: null,
    // The desktop front end, built by hand.
    notBuilt: {'qunleashed_ulcbrute_unity.c', 'ulcbrute_cli.c'},
  ),
];

void main() {
  test('every library with a pod is checked here', () {
    expect(
      _libraries.map((library) => library.dir),
      unorderedEquals([
        for (final dir in Directory('lib/modules/cpp').listSync())
          if (Directory('${dir.path}/apple').existsSync())
            dir.path.replaceAll(r'\', '/'),
      ]),
    );
  });

  for (final library in _libraries) {
    group(library.name, () {
      /// The sources in [dir], relative to it.
      List<String> sourcesIn(String dir) =>
          Directory(dir)
              .listSync(recursive: true)
              .whereType<File>()
              .map((f) => f.path.replaceAll(r'\', '/').split('$dir/').last)
              .where((p) => p.endsWith('.c'))
              .where((p) => !library.notBuilt.contains(p.split('/').last))
              .toList(growable: false);

      late String cmake;
      late String unity;

      setUpAll(() {
        cmake = File('${library.dir}/CMakeLists.txt')
            .readAsStringSync()
            // A source that only a comment names is not built.
            .replaceAll(RegExp('#.*'), '');
        unity = File(library.unity).readAsStringSync();
      });

      test('the pod compiles the unity file', () {
        final slash = library.unity.lastIndexOf('/');
        final podspec = File(
          '${library.unity.substring(0, slash)}/'
          'qunleashed_${library.name}.podspec',
        ).readAsStringSync();
        expect(
          RegExp(
            r"^ *s\.source_files *= *'(.*)'$",
            multiLine: true,
          ).allMatches(podspec).map((match) => match.group(1)),
          [library.unity.substring(slash + 1)],
        );
      });

      test('the two build lists agree with what is on disk', () {
        final missing = <String>[];
        for (final dir in [library.dir, ?library.vendored]) {
          final sources = sourcesIn(dir);
          expect(
            sources,
            isNotEmpty,
            reason:
                'the glob has to find the sources in $dir for this to '
                'mean anything',
          );
          for (final relative in sources) {
            final name = relative.split('/').last;
            // CMake lists paths relative to its own directory; the unity file
            // uses `../` prefixes. Matching on the tail of each covers both
            // without caring how either spells the prefix.
            final tail = RegExp.escape(relative);
            if (!RegExp(
              r'(^|[\s/])'
              '$tail'
              r'\b',
              multiLine: true,
            ).hasMatch(cmake)) {
              missing.add('CMakeLists.txt: $relative');
            }
            if (!RegExp(
              '^#include ".*/${RegExp.escape(name)}"'
              r'$',
              multiLine: true,
            ).hasMatch(unity)) {
              missing.add('unity: $relative');
            }
          }
        }

        expect(
          missing,
          isEmpty,
          reason:
              'a C source that is in neither list is not compiled on that '
              'platform, and the symptom is a link error somewhere else',
        );
      });
    });
  }
}
