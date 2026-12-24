// A guard on `ios/Runner/FolderPicker.swift`: no CI job runs it, and none on a
// pull request compiles it. #707.
//
// `macos_renderer_guard_test.dart` is the pattern: read the source as text, on
// every pull request, and pin what a change could break in silence. What this
// cannot see is iOS itself - whether the picked folder really opens.
import 'package:flutter_test/flutter_test.dart';

import 'source_code.dart';

void main() {
  // Late, because a file that is missing fails the test that reads it.
  late final swift = SourceCode('ios/Runner/FolderPicker.swift');
  late final dart = SourceCode('lib/components/folder_pick.dart');

  /// What the Swift function that starts with [signature] does.
  String body(String signature) => swift.function(signature).text;

  test('the Xcode project builds the picker', () {
    final project = readSource('ios/Runner.xcodeproj/project.pbxproj');
    // Without all of these the iOS build fails, and the first one to run is
    // the dev build after the merge.
    final build = RegExp(
      r'([0-9A-F]{24}) /\* FolderPicker\.swift in Sources \*/ = \{'
      r'isa = PBXBuildFile; fileRef = ([0-9A-F]{24}) ',
    ).firstMatch(project)!;
    final [id!, ref!] = build.groups([1, 2]);
    expect(
      project,
      contains('$ref /* FolderPicker.swift */ = {isa = PBXFileReference;'),
    );

    /// The list called [name] that has `AppDelegate.swift` in it.
    String listed(String isa, String name) =>
        RegExp('isa = $isa;.*?$name = \\((.*?)\\);', dotAll: true)
            .allMatches(project)
            .map((list) => list.group(1)!)
            .singleWhere((list) => list.contains('AppDelegate.swift'));
    expect(
      listed('PBXGroup', 'children'),
      contains('$ref /* FolderPicker.swift */,'),
    );
    expect(
      listed('PBXSourcesBuildPhase', 'files'),
      contains('$id /* FolderPicker.swift in Sources */,'),
    );
  });

  test('the app registers it', () {
    expect(
      SourceCode('ios/Runner/AppDelegate.swift').text,
      contains('FolderPicker.register(with: registrar)'),
    );
  });

  test('both sides use the same names', () {
    for (final name in [
      'qunleashed/folder_picker',
      'dir',
      'release',
      'folder_unreadable',
    ]) {
      expect(swift.text, contains('"$name"'), reason: 'the Swift side');
      expect(dart.text, contains("'$name'"), reason: 'the Dart side');
    }
  });

  test('a picked folder is open until it is given back', () {
    const stop = 'url.stopAccessingSecurityScopedResource()';
    final picked = body('func documentPicker(');
    expect(picked, contains('url.startAccessingSecurityScopedResource()'));
    expect(picked, contains('self.folders[url.path, default: []].append(url)'));
    // Once, for a folder that does not open.
    expect(stop.allMatches(picked), hasLength(1));
    expect(picked, isNot(contains('defer')));
    expect(
      body('private func release('),
      contains('.stopAccessingSecurityScopedResource()'),
    );
  });

  test('a cancel and a swipe end the pick', () {
    // Without its delegates the picker reports neither.
    final pick = body('private func pick(');
    expect(pick, contains('picker.delegate = self'));
    expect(pick, contains('picker.presentationController?.delegate = self'));
    for (final delegate in [
      'func documentPickerWasCancelled(',
      'func presentationControllerWillDismiss(',
      'func presentationControllerDidDismiss(',
    ]) {
      expect(body(delegate), contains('cancel()'), reason: delegate);
    }
  });

  test('a pick whose picker is gone gives way to the next', () {
    expect(
      body('private func pick('),
      matches(
        RegExp(
          r'if pending != nil, picker\?\.presentingViewController != nil \{'
          r'\s*result\(nil\)\s*return\s*\}\s*cancel\(\)',
        ),
      ),
    );
  });
}
