import 'dart:async';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flipperlib/flipperlib.dart' hide File;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/archive/category.dart';
import 'package:qunleashed/components/cancel_button.dart';
import 'package:qunleashed/components/dialogs/name.dart';
import 'package:qunleashed/pages/archive/browser/widgets/transfer_bar.dart';
import 'package:qunleashed/pages/archive/editor/page.dart';
import 'package:qunleashed/pages/archive/incoming/page.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/services/incoming_file/service.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:re_editor/re_editor.dart';

import 'card_flipper.dart';
import 'firmware_fixture.dart';
import 'kept_lines.dart';
import 'picker_fakes.dart';
import 'pump_until.dart';

/// A card whose writes can be held after their first frame.
class _SlowFlipper extends CardFlipper {
  _SlowFlipper(super.files);

  Completer<void>? hold;

  @override
  Future<List<Main>> callRpcFramesMulti(
    Future<void> Function(Future<void> Function(Main frame) sendFrame) send, {
    Duration timeout = const Duration(seconds: 8),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
    void Function(Main frame)? onFrame,
    bool retainFrames = true,
    bool interleavable = false,
  }) => super.callRpcFramesMulti(
    (sendFrame) => send((frame) async {
      await sendFrame(frame);
      await hold?.future;
    }),
  );
}

/// A file from another app, open in the editor: saved to the phone, and
/// uploaded to the Flipper.
void main() {
  late io.Directory folder;
  late DeviceController device;
  late _SlowFlipper card;

  setUp(() {
    recordKeptLines();
    folder = io.Directory.systemTemp.createTempSync('qunleashed_incoming');
    card = _SlowFlipper({'/ext/readme.txt': ''});
  });
  tearDown(() {
    if (folder.existsSync()) folder.deleteSync(recursive: true);
  });

  Future<void> open(
    WidgetTester tester, {
    String name = 'Gate.sub',
    String body = 'one\n',
  }) async {
    // As the Android side leaves it: the name is not in the path.
    final copy = io.File('${folder.path}/content')..writeAsStringSync(body);
    (device, _) = mountedDevice();
    await tester.pumpWidget(
      wrapWithDevice(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => IncomingFilePage(
                  client: card,
                  file: CopiedFile(name: name, path: copy.path),
                  name: name,
                  category: ArchiveCategory.subghz,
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
    await shows(tester, find.byType(CodeEditor));
  }

  void type(WidgetTester tester, String text) =>
      tester.widget<CodeEditor>(find.byType(CodeEditor)).controller!.text =
          text;

  Future<void> tapUpload(WidgetTester tester, {required Finder until}) async {
    await tester.tap(find.byIcon(Icons.upload_rounded).first);
    await shows(tester, until);
  }

  final uploaded = find.text(l10nGlobal.incomingUploaded('/ext/subghz'));
  final question = find.text(l10nGlobal.keyDictsLeaveTitle);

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
    await runTurns(tester);
    expect(held(card, '/ext/subghz'), {'Gate.sub': 'mine'});
    expect(uploaded, findsNothing);

    await tapUpload(tester, until: find.text(l10nGlobal.fmConflictReplace));
    await tester.tap(find.text(l10nGlobal.fmConflictReplace));
    await shows(tester, uploaded);
    expect(held(card, '/ext/subghz'), {'Gate.sub': 'one\n'});
    await closeDevice(tester, device);
  });

  testWidgets(
    'closing asks after a skipped upload, not after one that arrived',
    (tester) async {
      card.files['/ext/subghz/Gate.sub'] = 'mine';
      await open(tester);
      type(tester, 'two');
      await tester.pump();
      await tapUpload(tester, until: find.text(l10nGlobal.fmConflictSkip));
      await tester.tap(find.text(l10nGlobal.fmConflictSkip));
      await runTurns(tester);
      await tester.pageBack();
      await shows(tester, question);
      await tester.tap(find.text(l10nGlobal.keyDictsStay));
      await runTurns(tester, turns: 60);

      await tapUpload(tester, until: find.text(l10nGlobal.fmConflictReplace));
      await tester.tap(find.text(l10nGlobal.fmConflictReplace));
      await shows(tester, uploaded);
      await tester.pageBack();
      await runTurns(tester, turns: 60);
      expect(question, findsNothing);
      expect(find.byType(TextEditorPage), findsNothing);
      await closeDevice(tester, device);
    },
  );

  testWidgets('a name the Flipper cannot keep is asked for again', (
    tester,
  ) async {
    await open(tester, name: '\u0413\u0430\u0440\u0430\u0436.sub');
    type(tester, 'two');
    await tester.pump();
    await tapUpload(tester, until: find.byType(QNameDialog));
    await tester.tap(find.text(l10nGlobal.commonCancel));
    await runTurns(tester, turns: 60);
    expect(find.byType(QNameDialog), findsNothing);
    await tester.pageBack();
    await shows(tester, question);
    await tester.tap(find.text(l10nGlobal.keyDictsStay));
    await runTurns(tester, turns: 60);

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
    await shows(tester, uploaded);
    expect(held(card, '/ext/subghz'), {'Garage.sub': 'two'});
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
    await shows(tester, find.text(l10nGlobal.editorSaved));
    // Longer than a page takes to slide away.
    await tester.pump(const Duration(seconds: 1));

    expect(picker.savedBytes, Uint8List.fromList('two'.codeUnits));
    expect(find.byType(TextEditorPage), findsOneWidget);
    await closeDevice(tester, device);
  });

  testWidgets('a save backed out of says nothing and stays open', (
    tester,
  ) async {
    final picker = StubFilePicker();
    FilePickerPlatform.instance = picker;
    await open(tester);
    type(tester, 'two');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.save));
    await runTurns(tester);
    expect(picker.calls, 1);
    await tester.pump(const Duration(seconds: 1));

    expect(find.text(l10nGlobal.editorSaved), findsNothing);
    expect(find.text(l10nGlobal.editorSaveFailed), findsNothing);
    expect(find.byType(TextEditorPage), findsOneWidget);
    await tester.pageBack();
    await shows(tester, question);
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
    await runTurns(tester);

    expect(find.textContaining(l10nGlobal.editorSaveFailed), findsOneWidget);
    expect(keptLines.single, contains('FileSystemException'));
    expect(keptLines.join(), isNot(contains('Gate')));
    await closeDevice(tester, device);
  });

  testWidgets('an upload shows how far it is, and can be cancelled', (
    tester,
  ) async {
    card.hold = Completer<void>();
    await open(tester);
    type(tester, 'a' * 5000);
    await tester.pump();
    expect(find.byType(TransferBar), findsNothing);
    await tapUpload(tester, until: find.byType(TransferBar));
    expect(find.text(l10nGlobal.fmUploadingOf('Gate.sub', 1, 1)), findsOne);

    await tester.tap(find.byType(QCancelButton));
    await tester.pump();
    expect(find.text(l10nGlobal.fmCancelling), findsOneWidget);
    card.hold!.complete();
    await shows(tester, find.text(l10nGlobal.fmTransferCancelled));
    expect(held(card, '/ext/subghz'), isEmpty);
    expect(find.byType(TransferBar), findsNothing);
    await tester.pageBack();
    await shows(tester, question);
    await closeDevice(tester, device);
  });

  testWidgets('a failed upload says so', (tester) async {
    card.silent.add('/ext/subghz');
    await open(tester);
    type(tester, 'two');
    await tester.pump();
    await tapUpload(
      tester,
      until: find.textContaining(l10nGlobal.fmUploadFailedCount(1, '')),
    );
    expect(uploaded, findsNothing);
    expect(held(card, '/ext/subghz'), isEmpty);
    await tester.pageBack();
    await shows(tester, question);
    await closeDevice(tester, device);
  });

  testWidgets('a file that is there already is not left without a word', (
    tester,
  ) async {
    card.files['/ext/subghz/Gate.sub'] = 'one\n';
    await open(tester);
    await tapUpload(tester, until: find.text(l10nGlobal.fmConflictReplace));
    await tester.tap(find.text(l10nGlobal.fmConflictReplace));
    await shows(tester, uploaded);
    expect(card.writes, 0);
    await closeDevice(tester, device);
  });

  testWidgets('closed while it uploads, it finishes and says so', (
    tester,
  ) async {
    card.hold = Completer<void>();
    await open(tester);
    await tapUpload(tester, until: find.byType(TransferBar));
    await tester.pageBack();
    await runTurns(tester, turns: 60);
    expect(find.byType(TextEditorPage), findsNothing);
    // As `openIncomingFile` does now.
    folder.deleteSync(recursive: true);

    card.hold!.complete();
    await shows(tester, uploaded);
    expect(held(card, '/ext/subghz'), {'Gate.sub': 'one\n'});
    await closeDevice(tester, device);
  });
}
