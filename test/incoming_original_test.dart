import 'dart:io' as io;

import 'package:flipperlib/flipperlib.dart' hide File;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/app/incoming_file.dart';
import 'package:qunleashed/app/routes.dart';
import 'package:qunleashed/components/archive/category.dart';
import 'package:qunleashed/components/dialogs/connection.dart';
import 'package:qunleashed/components/path.dart';
import 'package:qunleashed/pages/apps/install_file/page.dart';
import 'package:qunleashed/pages/archive/editor/page.dart';
import 'package:qunleashed/pages/archive/incoming/page.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/services/incoming_file/service.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/storage/paths.dart';
import 'package:re_editor/re_editor.dart';

import 'archive_fakes.dart';
import 'card_flipper.dart';
import 'connect_transport_labels_test.dart' show FakePickerClient;
import 'fap_fixture.dart';
import 'firmware_fixture.dart';
import 'kept_lines.dart';
import 'pump_until.dart';
import 'quiet_device_title.dart';

class _Card extends CardFlipper {
  _Card() : super({'/ext/readme.txt': ''});

  bool connected = true;

  @override
  bool get isRpcReady => connected;
}

/// The app's client when no Flipper is connected. The window that picks one and
/// the title bar both read it.
class _NoFlipper extends FakePickerClient with QuietDeviceTitle {}

/// The user's own file, opened where it is, as a computer does.
///
/// Its folder is the user's: in the app it is Downloads or the desktop. So most
/// cases compare the whole folder before and after.
void main() {
  useTempArchiveRoot('incoming_original');

  late io.Directory folder;
  late DeviceController device;
  late _Card card;

  /// What is in [folder], at any depth: each file with what it holds, each
  /// folder with null.
  Map<String, String?> held() => {
    for (final entry in folder.listSync(recursive: true))
      entry.path
          .substring(folder.path.length + 1)
          .replaceAll(r'\', '/'): entry is io.File
          ? String.fromCharCodes(entry.readAsBytesSync())
          : null,
  };

  /// The folders in the system's temporary one that an upload of [name] made.
  /// By name, because other tests upload at the same time.
  List<String> scratch(String name) => [
    for (final entry in io.Directory.systemTemp.listSync())
      if (basename(entry.path.replaceAll(r'\', '/'))
              .startsWith(kUploadTempPrefix) &&
          io.File('${entry.path}/$name').existsSync())
        entry.path,
  ];

  setUpAll(registerAppRoutes);

  setUp(() {
    recordKeptLines();
    folder = io.Directory.systemTemp.createTempSync('qunleashed_original');
    // Named like the folder an upload used to make beside its file.
    io.Directory('${folder.path}/upload').createSync();
    io.File('${folder.path}/upload/thesis.txt').writeAsStringSync('mine');
    io.File('${folder.path}/notes.txt').writeAsStringSync('mine too');
    card = _Card();
  });
  tearDown(() {
    if (folder.existsSync()) folder.deleteSync(recursive: true);
  });

  io.File put(String name, List<int> bytes) =>
      io.File('${folder.path}/$name')..writeAsBytesSync(bytes);

  Future<void> open(
    WidgetTester tester,
    io.File file, {
    required Finder until,
    FlipperClient? around,
  }) async {
    if (around == null) {
      (device, _) = mountedDevice();
    } else {
      device = DeviceController(client: around);
    }
    await tester.pumpWidget(
      wrapWithDevice(
        Builder(
          builder: (context) => TextButton(
            onPressed: () =>
                openIncomingFile(context, OriginalFile(file.path), card),
            child: const Text('open'),
          ),
        ),
        device,
      ),
    );
    await tester.tap(find.text('open'));
    await shows(tester, until);
  }

  void type(WidgetTester tester, String text) =>
      tester.widget<CodeEditor>(find.byType(CodeEditor)).controller!.text =
          text;

  /// Back to where [open] started, and long enough for anything that would
  /// be deleted then to be gone.
  Future<void> leave(WidgetTester tester) async {
    await tester.pageBack();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await runTurns(tester);
    expect(find.byType(IncomingFilePage), findsNothing);
    expect(find.byType(InstallFilePage), findsNothing);
  }

  // A second editor would have the text from before a save in the first.
  testWidgets('opened again, also through a link, it stays in one editor', (
    tester,
  ) async {
    final file = put(
      'Gate.sub',
      'Filetype: Flipper SubGhz Key File\n'.codeUnits,
    );
    final link = io.Link('${folder.path}/Link.sub')..createSync(file.path);
    await open(tester, file, until: find.byType(CodeEditor));
    final pages = find.byType(IncomingFilePage, skipOffstage: false);
    final context = tester.element(find.byType(IncomingFilePage));

    openIncomingFile(context, OriginalFile(link.path), card).ignore();
    await shows(tester, find.text(l10nGlobal.incomingAlreadyOpen));
    expect(pages, findsOneWidget);

    await leave(tester);
    await tester.tap(find.text('open'));
    await shows(tester, find.byType(CodeEditor));
    await leave(tester);
    await closeDevice(tester, device);
  }, skip: io.Platform.isWindows); // Making a link needs a right there.

  testWidgets('saved, uploaded and closed, it is the only file that changed', (
    tester,
  ) async {
    // A browser added the `.txt`. The Flipper gets the name without it, and
    // Save goes to the file that has it. The process number makes the name
    // unique, because [scratch] also sees the folders of other test runs.
    final name = 'Driveway${io.pid}.sub';
    final file = '$name.txt';
    final before = held();
    await open(
      tester,
      put(file, 'Filetype: Flipper SubGhz Key File\n'.codeUnits),
      until: find.byType(CodeEditor),
    );
    expect(find.text(name), findsOneWidget);

    type(tester, 'two');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.save));
    await shows(tester, find.text(l10nGlobal.editorSaved));
    expect(held(), {...before, file: 'two'});
    expect(find.byType(IncomingFilePage), findsOneWidget);

    // Not saved, so what is sent is not what is in the file.
    type(tester, 'three');
    await tester.pump();
    Map<String, String?>? during;
    List<String>? scratchDuring;
    card.onWrite = () {
      during ??= held();
      scratchDuring ??= scratch(name);
    };
    await tester.tap(find.byIcon(Icons.upload_rounded));
    await shows(tester, find.text(l10nGlobal.incomingUploaded('/ext/subghz')));
    expect(card.files['/ext/subghz/$name'], 'three');
    expect(during, {...before, file: 'two'});
    expect(scratchDuring, hasLength(1));
    // The Windows uninstall deletes by this list, so it also finds what an app
    // that was ended has left.
    expect(kAppTempNames, contains(kUploadTempPrefix));

    await leave(tester);
    expect(held(), {...before, file: 'two'});
    await runUntil(
      tester,
      () => !io.Directory(scratchDuring!.single).existsSync(),
      reason: 'the temporary file should be deleted',
    );
    expect(keptLines, isEmpty);
    await closeDevice(tester, device);
  });

  testWidgets('an app is offered for install, and nothing is touched', (
    tester,
  ) async {
    final file = put('snake.fap', buildFap());
    final before = held();
    await open(tester, file, until: find.byType(InstallFilePage));
    await leave(tester);
    expect(held(), before);
    await closeDevice(tester, device);
  });

  testWidgets('what is no Flipper file is named, and not touched', (
    tester,
  ) async {
    final file = put('Invoice.pdf', '%PDF'.codeUnits);
    final before = held();
    await open(
      tester,
      file,
      until: find.text(l10nGlobal.incomingUnsupportedTitle),
    );
    expect(find.text('Invoice.pdf'), findsOneWidget);
    await tester.tap(find.text(l10nGlobal.commonOk));
    await runTurns(tester);
    expect(held(), before);
    await closeDevice(tester, device);
  });

  testWidgets('one over the limit is refused, and one at it is not', (
    tester,
  ) async {
    final file = put('Big.pdf', const []);
    void resize(int bytes) => file.openSync(mode: io.FileMode.append)
      ..truncateSync(bytes)
      ..closeSync();
    resize(maxIncomingBytes + 1);
    await open(
      tester,
      file,
      until: find.text(l10nGlobal.incomingTooLarge('32.0 MB')),
    );
    await tester.tap(find.text(l10nGlobal.commonOk));
    await runTurns(tester);
    expect(file.lengthSync(), maxIncomingBytes + 1);
    expect(keptLines, isEmpty, reason: 'nothing of ours failed');
    await closeDevice(tester, device);

    resize(maxIncomingBytes);
    await open(
      tester,
      file,
      until: find.text(l10nGlobal.incomingUnsupportedTitle),
    );
    await closeDevice(tester, device);
  });

  testWidgets('one that is gone says why, and nothing about a phone', (
    tester,
  ) async {
    await open(
      tester,
      io.File('${folder.path}/My garage.sub'),
      until: find.text(l10nGlobal.incomingUnreadableTitle),
    );
    expect(find.text('My garage.sub'), findsOneWidget);
    expect(find.text(l10nGlobal.incomingUnreadable), findsNothing);
    final failed = l10nGlobal.fmFailedBecause(l10nGlobal.editorReadFailed, '');
    final said = tester.widget<Text>(find.textContaining(failed)).data!;
    expect(said.length, greaterThan(failed.length), reason: 'it says why');
    expect(said, isNot(contains('garage')));
    expect(keptLines.single, contains('PathNotFoundException'));
    expect(keptLines.single, isNot(contains('garage')));
    await closeDevice(tester, device);
  });

  testWidgets('a save that fails says why, and the log has no path', (
    tester,
  ) async {
    await open(
      tester,
      put('Gate.sub', 'one\n'.codeUnits),
      until: find.byType(CodeEditor),
    );
    folder.deleteSync(recursive: true);
    type(tester, 'two');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.save));
    final failed = l10nGlobal.fmFailedBecause(l10nGlobal.editorSaveFailed, '');
    await shows(tester, find.textContaining(failed));
    expect(find.text(failed), findsNothing, reason: 'it should say why');

    expect(
      keptLines.single,
      endsWith('[TextEditor] write failed: PathNotFoundException'),
    );
    expect(find.byType(TextEditorPage), findsOneWidget);
    await closeDevice(tester, device);
  });

  testWidgets('one the editor cannot read leaves no path in the log', (
    tester,
  ) async {
    (device, _) = mountedDevice();
    await tester.pumpWidget(
      wrapWithDevice(
        IncomingFilePage(
          client: card,
          file: OriginalFile('${folder.path}/My garage.sub'),
          name: 'My garage.sub',
          category: ArchiveCategory.subghz,
        ),
        device,
      ),
    );
    await shows(tester, find.textContaining(l10nGlobal.editorReadFailed));
    expect(
      keptLines.single,
      endsWith('[TextEditor] read failed: PathNotFoundException'),
    );
    await closeDevice(tester, device);
  });

  testWidgets('without a Flipper only the upload asks for one', (tester) async {
    card.connected = false;
    final before = held();
    await open(
      tester,
      put('Gate.sub', 'one\n'.codeUnits),
      until: find.byType(CodeEditor),
      around: _NoFlipper(),
    );
    type(tester, 'two');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.save));
    await shows(tester, find.text(l10nGlobal.editorSaved));
    expect(find.byType(ConnectionDialog), findsNothing);

    type(tester, 'three');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.upload_rounded));
    await shows(tester, find.byType(ConnectionDialog));
    expect(card.writes, 0);
    expect(held(), {...before, 'Gate.sub': 'two'});

    Navigator.of(tester.element(find.byType(ConnectionDialog))).pop();
    await runTurns(tester, turns: 60);
    await tester.pageBack();
    await shows(tester, find.text(l10nGlobal.keyDictsLeaveTitle));
    await closeDevice(tester, device);
  });
}
