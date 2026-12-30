// A guard on the wiring that keeps the native FFI entry points reachable on
// Apple.
//
// The bug this was written for shipped: on iOS and macOS the qunleashed_mfkey32
// sources used to compile straight into the Runner executable, and the linker
// dropped every function in them, because only Dart calls them and it does so by
// name at runtime. Every MIFARE recovery path was dead on both Apple platforms,
// and the one that said anything blamed the build. The note in
// `lib/modules/cpp/qunleashed_export.h` has the mechanism.
//
// What keeps them now is that every library is a pod, and so a framework of its
// own: five lines in each of two Podfiles. `used` on QUNLEASHED_EXPORT would do
// it for one that is compiled into the app again. Nothing else in the tree
// notices if either goes. The release job checks the linked binary
// (`.github/scripts/check_ffi_exports.sh`), but that runs on no pull request, on
// a machine this project does not have, after a full Xcode build - so it is the
// backstop. These are the checks that can run on every PR on Linux, which is
// where a "simplification" of the macro would be caught.
//
// It also holds the native libraries to one list: `native.dart`, the CMake
// files, the Podfiles and the two release scripts (#341). That group has its
// own note.
//
// What it cannot see:
//
//  * Whether the linker actually kept the symbols. That is the whole point of
//    the release-time check; this one only pins the inputs.
//  * Whether the pods end up embedded in the bundle. All this reads is the
//    Podfiles, and that each podspec they point at exists. That a pod's unity
//    file includes every source is `hardnested_sources_wired_test.dart`'s.
//  * An entry point added to the C without a Dart caller, or the reverse.
//    The release-time guard derives its list from the C, so it would cover the
//    first; neither covers the second.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'native_sources.dart';
import 'source_files.dart';

/// The one definition of the macro every exported function carries.
const _exportHeader = '$cppDir/qunleashed_export.h';

void main() {
  group('QUNLEASHED_EXPORT', () {
    test('is defined in $_exportHeader and nowhere else', () {
      final define = RegExp(r'#\s*define\s+QUNLEASHED_EXPORT\b');
      expect(
        gitVisibleFilesIn(['$cppDir/*.c', '$cppDir/*.h'])
            .where((path) => define.hasMatch(File(path).readAsStringSync())),
        [_exportHeader],
      );
    });

    test('keeps `used`', () {
      // The _WIN32 branch is dllexport, which already implies retention; it
      // is the else branch that has to say so.
      expect(
        File(_exportHeader).readAsLinesSync(),
        contains(
          '#define QUNLEASHED_EXPORT '
          '__attribute__((visibility("default"), used))',
        ),
        reason:
            'Dropping `used` lets the linker strip these symbols from any '
            'library that is linked into the Apple app itself. '
            'visibility("default") does not keep them - it says who may see '
            'the symbol, not that the linker must emit it.',
      );
    });
  });

  // #341. The app opens its libraries by name in `native.dart`, the CMake files
  // and the Podfiles name them again, and two scripts look for each one in a
  // release build: `build/windows.ps1`, and `check_linux_abi.sh` for Linux. Both
  // read `native.dart` themselves, but neither sees a real build before a
  // release, so this is what holds all of it to one list before a merge.
  group('the native libraries the app opens', () {
    /// How both scripts find them. The same text in `sed` and in PowerShell.
    const pattern = r"openNativeLibrary\('([A-Za-z0-9_]+)'\)";
    // One per line, as `check_linux_abi.sh` takes it. `windows.ps1` takes
    // every match.
    final opened = [
      for (final line in File(nativeBindingPath).readAsLinesSync())
        if (RegExp(pattern).firstMatch(line) case final match?) match.group(1)!,
    ];

    String uncommented(String path) => File(path)
        .readAsStringSync()
        // An entry that is commented out is not there.
        .replaceAll(RegExp('[ \t]*#.*'), '');

    Set<String> named(String path, String within, String name) {
      final block = RegExp(
        within,
        multiLine: true,
      ).allMatches(uncommented(path));
      return {
        for (final found in block)
          for (final match in RegExp(name).allMatches(found.group(0)!))
            match.group(1)!,
      };
    }

    test('are all found by the pattern the release scripts use', () {
      final calls = [
        for (final path in dartFilesUnderLib())
          for (final _ in 'openNativeLibrary('.allMatches(
            File(path).readAsStringSync(),
          ))
            path,
      ];
      expect(
        calls,
        List.filled(opened.length + 1, nativeBindingPath),
        reason:
            'each call has to be in $nativeBindingPath, on a line of its own '
            'with the name written out: the release scripts refuse a build '
            'over one they cannot read there, and never see one in another '
            'file',
      );
    });

    // A list kept by hand in a script goes stale without a word, at a release
    // too: the script checks only what it lists. Both missed ulcbrute that way.
    for (final script in [
      '.github/scripts/check_linux_abi.sh',
      '.github/scripts/build/windows.ps1',
    ]) {
      test('are read off $nativeBindingPath by ${script.split('/').last}', () {
        final code = File(script)
            .readAsLinesSync()
            .where((line) => !line.trimLeft().startsWith('#'))
            .join('\n');
        expect(code, contains(pattern));
        for (final library in opened) {
          final name = library.replaceFirst('qunleashed_', '');
          expect(code, isNot(contains(name)));
        }
      });
    }

    test('are all built', () {
      final directories = named(
        'lib/modules/cpp/CMakeLists.txt',
        r'^add_subdirectory\(.*\)$',
        r'\((\w+)\)',
      );
      expect({
        for (final directory in directories)
          ...named(
            'lib/modules/cpp/$directory/CMakeLists.txt',
            r'^add_library\(\w+ SHARED',
            r'\((\w+) ',
          ),
      }, unorderedEquals(opened));
    });

    test('are all built for Android', () {
      // Gradle has no list of its own, only the path of the file above, and
      // nothing at a release looks for the libraries in an APK.
      final gradle = File('android/app/build.gradle.kts')
          .readAsStringSync()
          .replaceAll(RegExp('//.*'), '');
      expect(gradle, contains('file("../../lib/modules/cpp/CMakeLists.txt")'));
    });

    for (final platform in ['ios', 'macos']) {
      test('are all pods of the $platform app', () {
        expect(
          named('$platform/Podfile', r"^ *pod 'qunleashed_.*$", r"'(\w+)'"),
          unorderedEquals(opened),
        );
        for (final library in opened) {
          final pod =
              '$cppDir/${library.replaceFirst('qunleashed_', '')}/apple';
          expect(
            File('$platform/Podfile').readAsLinesSync(),
            contains("  pod '$library', :path => '../$pod'"),
          );
          expect(File('$pod/$library.podspec').existsSync(), isTrue);
        }
      });

      test('are frameworks of their own in the $platform app', () {
        // Linked statically, a pod whose functions only Dart calls is left out
        // of the app, and `used` does not save it.
        expect(
          File('$platform/Podfile').readAsLinesSync(),
          contains('  use_frameworks!'),
        );
      });
    }

    for (final platform in ['linux', 'windows']) {
      final project = '$platform/CMakeLists.txt';
      final runner = '$platform/runner/CMakeLists.txt';
      test('are all built before the $platform app, and bundled with it', () {
        // One loop, whose header names them all...
        final loops = RegExp(
          r'^foreach\(ffi_target\s([^)]*)\)([\s\S]*?)^endforeach\(\)',
          multiLine: true,
        ).allMatches(uncommented(project)).toList();
        expect(
          loops,
          hasLength(1),
          reason: 'one foreach(ffi_target ...) loop in $project',
        );
        final [names, body] = loops.single.groups([1, 2]);
        expect(names!.trim().split(RegExp(r'\s+')), unorderedEquals(opened));
        // ...and whose body does exactly these two things with each name.
        // `DESTINATION` matters: outside `lib/` on Linux, or anywhere but
        // beside the executable on Windows, the app does not find them.
        expect(
          body!.trim().replaceAll(RegExp(r'\s+'), ' '),
          r'add_dependencies(${BINARY_NAME} ${ffi_target}) '
          r'install(FILES "$<TARGET_FILE:${ffi_target}>" '
          r'DESTINATION "${INSTALL_BUNDLE_LIB_DIR}" COMPONENT Runtime)',
        );
        expect(
          RegExp(r'qunleashed_\w+|lib/modules/cpp')
              .allMatches(uncommented(runner))
              .map((match) => match[0]),
          isEmpty,
          reason:
              '$runner must not add or name them: $project adds them, makes '
              'the app depend on them and installs them (#342).',
        );
      });
    }
  });

  test('every native lookup reports a missing symbol the same way', () {
    // lookupFunction signals a missing symbol with a bare ArgumentError, which
    // this codebase cannot tell apart from an FFI allocation failure or a
    // refused dictionary entry. Three of the four call sites used to let it
    // through, so one stripped build aborted two screens with a generic failure
    // and told a third it was the build's fault. They go through
    // lookupNativeFunction now, which turns it into NativeEngineUnavailable.
    //
    // Counted in pairs rather than forbidden outright, because the wrapper takes
    // the lookup as a callback - the analyzer will not accept a type variable
    // for lookupFunction's native signature, so the call has to stay written out
    // at each site. What this pins is that the two appear the same number of
    // times per file. It cannot see that a given wrapper encloses a given
    // lookup; a file with one of each, wrongly arranged, would pass.
    expect(
      File(nativeBindingPath).existsSync(),
      isTrue,
      reason:
          'the exemption below is a path comparison, so a move that this '
          'constant did not follow would stop matching silently rather than '
          'fail here',
    );
    final offenders = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final normalised = entity.path.replaceAll(r'\', '/');
      // `lib/modules` is the submodules and the C sources. flipperlib has FFI
      // of its own, governed by its own repository.
      if (normalised.contains('lib/modules/')) continue;
      // The wrapper's own definition is the one bare call there should be.
      if (normalised.endsWith(nativeBindingPath)) continue;
      final source = entity.readAsStringSync();
      final lookups = '.lookupFunction<'.allMatches(source).length;
      final wrapped = 'lookupNativeFunction('.allMatches(source).length;
      if (lookups != wrapped) {
        offenders.add('$normalised ($lookups lookups, $wrapped wrapped)');
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          'Wrap each lookup in lookupNativeFunction from services/native.dart, so '
          'a missing symbol raises NativeEngineUnavailable rather than an '
          'ArgumentError nothing can attribute.',
    );
  });
}
