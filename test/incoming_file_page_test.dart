import 'dart:io' as io;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/archive/category.dart';
import 'package:qunleashed/components/dialogs/name.dart';
import 'package:qunleashed/pages/archive/editor/page.dart';
import 'package:qunleashed/pages/archive/incoming/page.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/telemetry/scrub.dart';
import 'package:re_editor/re_editor.dart';

import 'card_flipper.dart';
import 'firmware_fixture.dart';
import 'kept_lines.dart';
import 'picker_fakes.dart';

/// A file from another app, open in the editor: saved to the phone, uploaded
/// to the Flipper, and gone from the cache when it is closed.
void main() {
  late io.Directory folder;
  late DeviceController device;
  late CardFlipper card;

  setUp(() {
    recordKeptLines();
    folder = io.Directory.systemTemp.createTempSync('qunleashed_incoming');
    card = CardFlipper({'/ext/readme.txt': ''});
  });
  tearDown(() {
    if (folder.existsSync()) folder.deleteSync(recursive: true);
  });

  /// Real file reads and writes, which need real time, and then the frames
  /// that show them.
  ///
  /// [until] is for what must come of them: how many turns a read or a write
  /// takes is not fixed. What must not come has no such sign, and gets a
  /// number of turns that is ample here.
  Future<void> settle(WidgetTester tester, {bool Function()? until}) async {
    for (var i = 0; i < (until == null ? 15 : 400); i++) {
      if (until?.call() ?? false) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> open(
    WidgetTester tester, {
    String name = 'Gate.sub',
    ArchiveCategory category = ArchiveCategory.subghz,
  }) async {
    final copy = io.File('${folder.path}/$name')..writeAsStringSync('one\n');
    (device, _) = mountedDevice();
    await tester.pumpWidget(
      wrapWithDevice(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => IncomingFilePage(
                  client: card,
                  localPath: copy.path,
                  category: category,
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
        device,
      ),
    );
    await tester.tap(find.text('open'));
    final editor = find.byType(CodeEditor);
    await settle(tester, until: () => editor.evaluate().isNotEmpty);
    // The slide in, or a tap lands where a button is not yet.
    await tester.pump(const Duration(seconds: 1));
    expect(editor, findsOneWidget);
  }

  void type(WidgetTester tester, String text) =>
      tester.widget<CodeEditor>(find.byType(CodeEditor)).controller!.text =
          text;

  Future<void> tapUpload(WidgetTester tester, {required Finder until}) async {
    await tester.tap(find.byIcon(Icons.upload_rounded).first);
    await settle(tester, until: () => until.evaluate().isNotEmpty);
    expect(until, findsOneWidget);
  }

  final uploaded = find.text(l10nGlobal.incomingUploaded('/ext/subghz'));

  testWidgets('uploads what is on screen into its folder, and makes it', (
    tester,
  ) async {
    await open(tester);
    type(tester, 'two');
    await tester.pump();
    await tapUpload(tester, until: uploaded);

    expect(held(card, '/ext/subghz'), {'Gate.sub': 'two'});
    expect(find.byType(TextEditorPage), findsOneWidget);
    await closeDevice(tester, device);
  });

  testWidgets('asks before it replaces a file, and keeps it on a no', (
    tester,
  ) async {
    card.files['/ext/subghz/Gate.sub'] = 'mine';
    await open(tester);
    await tapUpload(tester, until: find.text(l10nGlobal.fmConflictSkip));
    expect(held(card, '/ext/subghz'), {'Gate.sub': 'mine'});

    await tester.tap(find.text(l10nGlobal.fmConflictSkip));
    await settle(tester);
    expect(held(card, '/ext/subghz'), {'Gate.sub': 'mine'});
    expect(uploaded, findsNothing);

    await tapUpload(tester, until: find.text(l10nGlobal.fmConflictReplace));
    await tester.tap(find.text(l10nGlobal.fmConflictReplace));
    await settle(tester, until: () => uploaded.evaluate().isNotEmpty);
    expect(held(card, '/ext/subghz'), {'Gate.sub': 'one\n'});
    await closeDevice(tester, device);
  });

  testWidgets('a name the Flipper cannot keep is asked for again', (
    tester,
  ) async {
    await open(tester, name: '\u0413\u0430\u0440\u0430\u0436.sub');
    await tapUpload(tester, until: find.byType(QNameDialog));
    expect(card.writes, 0);

    await tester.enterText(
      find.descendant(
        of: find.byType(QNameDialog),
        matching: find.byType(TextField),
      ),
      'Garage',
    );
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester, until: () => uploaded.evaluate().isNotEmpty);
    expect(held(card, '/ext/subghz'), {'Garage.sub': 'one\n'});
    await closeDevice(tester, device);
  });

  testWidgets('saves to the phone and stays open for the upload', (
    tester,
  ) async {
    final picker = StubFilePicker(saved: Uri.parse('content://x/1'));
    FilePickerPlatform.instance = picker;
    await open(tester);
    type(tester, 'two');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.save));
    await settle(tester);

    expect(picker.savedBytes, Uint8List.fromList('two'.codeUnits));
    expect(find.text(l10nGlobal.editorSaved), findsOneWidget);
    expect(find.byType(TextEditorPage), findsOneWidget);
    await closeDevice(tester, device);
  });

  testWidgets('a save backed out of says nothing and is still to do', (
    tester,
  ) async {
    FilePickerPlatform.instance = StubFilePicker();
    await open(tester);
    await tester.tap(find.byIcon(Icons.save));
    await settle(tester);

    expect(find.text(l10nGlobal.editorSaved), findsNothing);
    expect(find.text(l10nGlobal.editorSaveFailed), findsNothing);
    expect(find.byType(TextEditorPage), findsOneWidget);
    await closeDevice(tester, device);
  });

  testWidgets('a failed save says so and keeps the name out of the log', (
    tester,
  ) async {
    FilePickerPlatform.instance = StubFilePicker(
      failure: const io.FileSystemException('no space', '/x/Gate.sub'),
    );
    await open(tester);
    await tester.tap(find.byIcon(Icons.save));
    await settle(tester);

    expect(find.textContaining(l10nGlobal.editorSaveFailed), findsOneWidget);
    expect(keptLines.single, contains('FileSystemException'));
    expect(keptLines.join(), isNot(contains('Gate')));
    await closeDevice(tester, device);
  });

  testWidgets('its copy is deleted when it closes', (tester) async {
    await open(tester);
    expect(folder.existsSync(), isTrue);
    await tester.pageBack();
    await settle(tester, until: () => !folder.existsSync());
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(TextEditorPage), findsNothing);
    expect(folder.existsSync(), isFalse);
    await closeDevice(tester, device);
  });

  // The editor's own log lines name the file they are about.
  test('a report does not carry the name in the path of a copy', () {
    const path =
        '/data/user/0/com.darkflippers.qunleashed/cache/qunleashed_incoming/'
        '7b0b5d11-7f5d-4bcc-a047-3228a64346a3/My garage.sub';
    final line = Scrub.outbound('[TextEditor] write $path failed: $path');
    expect(line, isNot(contains('garage')));
    expect(line, isNot(contains('My')));
  });
}
