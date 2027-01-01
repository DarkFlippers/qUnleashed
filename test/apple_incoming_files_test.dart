// Holds the parts of "open a file" on macOS and iOS together: the types each
// Info.plist declares, what the app can open, and the words the runners and Dart
// say to each other. No pull request job compiles the runners. #776 #778.
//
// What this cannot see is the systems themselves: whether Finder and Files offer
// the app.
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/incoming_file/content.dart';
import 'package:qunleashed/services/incoming_file/service.dart';

import 'source_code.dart';

/// The dictionaries in the array called [key] in the [plist] tokens.
List<List<String>> _dicts(List<String> plist, String key) {
  final dicts = <List<String>>[];
  var depth = 0;
  for (final token in plist.skip(plist.indexOf('key:$key') + 1)) {
    if (token.endsWith('[')) depth++;
    if (token == 'dict[' && depth == 2) dicts.add([]);
    if (depth > 1) dicts.last.add(token);
    if (token.endsWith(']') && --depth == 0) return dicts;
  }
  fail('no end to $key');
}

/// The string called [key] in [dict], or the first in the array of that name.
String _string(List<String> dict, String key) => dict
    .skip(dict.indexOf('key:$key') + 1)
    .firstWhere((token) => token.startsWith('string:'))
    .substring('string:'.length);

void main() {
  late final ios = tokensOf('ios/Runner/Info.plist');

  /// The extension of each type listed under [key], by the type's name.
  Map<String, String> declared(String key) => {
    for (final type in _dicts(ios, key))
      _string(type, 'UTTypeIdentifier'): _string(
        type,
        'public.filename-extension',
      ),
  };

  // What the tests below find in the one holds for the other.
  test('both offer the same types', () {
    for (final key in [
      'CFBundleDocumentTypes',
      'UTImportedTypeDeclarations',
      'UTExportedTypeDeclarations',
    ]) {
      expect(
        _dicts(tokensOf('macos/Runner/Info.plist'), key),
        _dicts(ios, key),
      );
    }
  });

  test('every file the app opens has a type, but for .txt', () {
    final extensions = {
      ...declared('UTImportedTypeDeclarations'),
      ...declared('UTExportedTypeDeclarations'),
      // The system's own.
      'com.netscape.javascript-source': 'js',
    };
    final ranks = {
      for (final type in _dicts(ios, 'CFBundleDocumentTypes'))
        _string(type, 'LSItemContentTypes'): _string(type, 'LSHandlerRank'),
    };
    expect(ranks.keys.toSet(), extensions.keys.toSet());
    expect({
      for (final extension in extensions.values) '.$extension',
    }, incomingExtensions.toSet().difference({'.txt'}));
    // Never before the program the user has for subtitles and scripts.
    expect(
      {
        for (final MapEntry(:key, :value) in ranks.entries)
          if (value == 'Alternate') extensions[key],
      },
      {'sub', 'js'},
    );
  });

  test("a type is exported only when it is this app's own", () {
    expect(
      declared('UTExportedTypeDeclarations').keys,
      everyElement(startsWith('com.darkflippers.qunleashed.')),
    );
    expect(
      declared('UTImportedTypeDeclarations').keys,
      everyElement(startsWith('com.flipperdevices.')),
    );
  });

  for (final platform in ['macos', 'ios']) {
    group(platform, () {
      late final swift = SourceCode('$platform/Runner/IncomingFiles.swift');

      test('the Xcode project builds the receiver', () {
        expectXcodeBuilds(
          'IncomingFiles.swift',
          project: '$platform/Runner.xcodeproj/project.pbxproj',
        );
      });

      test('the runner and Dart use the same words', () {
        for (final word in [
          IncomingFiles.channelName,
          'take',
          'arrived',
          if (platform == 'macos') 'path' else ...['name', 'copy', 'cause'],
        ]) {
          expect(swift.text, contains('"$word"'));
        }
      });

      test('a file is given out once', () {
        swift.function('func handle(_ call').at('.removeFirst()');
      });
    });
  }

  test('macOS: registered while the window loads, and told of every file', () {
    SourceCode('macos/Runner/MainFlutterWindow.swift')
        .function('override func awakeFromNib()')
        .at('IncomingFiles.register(with:');
    SourceCode('macos/Runner/IncomingFiles.swift')
      ..at('registrar.addApplicationDelegate(files)')
      ..at('@objc(handleOpenURLs:)');
  });

  group('iOS:', () {
    late final swift = SourceCode('ios/Runner/IncomingFiles.swift');

    test('registered with the engine, and told of both ways in', () {
      SourceCode('ios/Runner/AppDelegate.swift')
          .function('func didInitializeImplicitFlutterEngine(')
          .at('IncomingFiles.register(with: registrar)');
      swift.at('registrar.addSceneDelegate(files)');
      // Flutter's own names, which are optional: another would never be called.
      swift.at('willConnectTo session: UISceneSession,');
      swift.at('openURLContexts URLContexts: Set<UIOpenURLContext>');
    });

    // Without the key iOS copies the file itself, and App Store Connect refuses
    // a build that has document types and does not say.
    test('files are opened where they are', () {
      expect(
        readSource('ios/Runner/Info.plist'),
        contains('<key>LSSupportsOpeningDocumentsInPlace</key>\n\t<true/>'),
      );
    });

    test('a copy is made while the original is open', () {
      final receive = swift.function('private func receive(_ url: URL');
      final start = receive.at('url.startAccessingSecurityScopedResource()');
      final copy = receive.at('Self.answer(for: url)');
      final stop = receive.at('url.stopAccessingSecurityScopedResource()');
      expect(start, lessThan(copy));
      expect(copy, lessThan(stop));
    });

    test('only what was left in the Inbox is deleted', () {
      final receive = swift.function('private func receive(_ url: URL');
      expect(receive.count('removeItem('), 1);
      expect(
        receive.text,
        contains(
          'if !inPlace, '
          'url.deletingLastPathComponent().lastPathComponent'
          '.hasSuffix("Inbox") {',
        ),
      );
    });
  });
}
