// What a file action does when another folder is opened while it runs (#718).
//
// The page used to join a file's name to the folder on screen right before each
// request, so a delete of several files went on in the folder opened meanwhile:
// it took the files of the same names there, and the Flipper answers "done" for
// a name that is not there at all.
import 'dart:async';
import 'dart:io' as io;

import 'package:file_picker/file_picker.dart';
import 'package:flipperlib/flipperlib.dart' hide File;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:protobuf/protobuf.dart' show GeneratedMessage;
import 'package:qunleashed/pages/archive/browser/controller.dart';
import 'package:qunleashed/pages/archive/browser/page.dart';
import 'package:qunleashed/pages/archive/browser/widgets/file_table.dart';
import 'package:qunleashed/pages/archive/widgets/drop_region.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'archive_fakes.dart';
import 'documents_root_fakes.dart';
import 'firmware_fixture.dart';
import 'picker_fakes.dart';

/// Records what it is asked to change or read, and can take its time over it.
class _Flipper extends FolderAndFileFlipper {
  /// Every request but a listing, as `delete /ext/a.txt`.
  final asked = <String>[];

  /// The folders listed.
  final listed = <String>[];

  /// Holds every request but a listing, once it is recorded.
  Completer<void>? hold;

  /// Holds the listing of [slow].
  Completer<void>? listing;
  String? slow;

  bool renames = true;

  @override
  List<Main> framesFor(Main request) => request.hasStorageListRequest()
      ? [
          listingOf({
            '/ext': [
              dir('badusb'),
              tag('a.txt'),
              tag('b.fap'),
              tag('c.fap'),
              tag('notes.txt'),
            ],
            '/ext/badusb': [
              dir('more'),
              tag('a.txt'),
              tag('new.txt'),
              tag('notes.txt'),
            ],
          }, request.storageListRequest.path),
        ]
      : const [];

  @override
  Future<FlipperRpcBatch<T>> callRpc<T extends GeneratedMessage>(
    Main request,
    T? Function(Main frame) pick, {
    Duration timeout = const Duration(seconds: 8),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
    void Function(Main frame)? onFrame,
  }) async {
    if (request.hasStorageListRequest()) {
      final path = request.storageListRequest.path;
      listed.add(path);
      if (path == slow) await listing!.future;
    }
    return super.callRpc(request, pick, timeout: timeout, onFrame: onFrame);
  }

  Future<void> _ask(String what) async {
    asked.add(what);
    await hold?.future;
  }

  @override
  Future<List<Main>> callRpcFrames(
    Main request, {
    Duration timeout = const Duration(seconds: 8),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
    void Function(Main frame)? onFrame,
    void Function()? onSent,
    bool retainFrames = true,
    bool interleavable = false,
    bool pipelined = true,
  }) async {
    if (request.hasStorageDeleteRequest()) {
      await _ask('delete ${request.storageDeleteRequest.path}');
    } else if (request.hasStorageRenameRequest()) {
      final rename = request.storageRenameRequest;
      await _ask('rename ${rename.oldPath} ${rename.newPath}');
      if (!renames) throw StateError('another storage');
    } else if (request.hasStorageReadRequest()) {
      await _ask('read ${request.storageReadRequest.path}');
    }
    return super.callRpcFrames(request, onFrame: onFrame);
  }

  @override
  Future<List<Main>> callRpcFramesMulti(
    Future<void> Function(Future<void> Function(Main frame) sendFrame) send, {
    Duration timeout = const Duration(seconds: 8),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
    void Function(Main frame)? onFrame,
    bool retainFrames = true,
    bool interleavable = false,
  }) async {
    final written = <String>{};
    await send((frame) async {
      if (frame.hasStorageWriteRequest()) {
        written.add('write ${frame.storageWriteRequest.path}');
      }
    });
    for (final what in written) {
      await _ask(what);
    }
    return const [];
  }
}

void main() {
  late DeviceController device;
  late _Flipper flipper;

  setUp(() {
    (device, _) = mountedDevice();
    flipper = _Flipper();
    useStubPathProvider(StubPathProvider());
    SharedPreferences.setMockInitialValues({});
    // For the cases that run real async: see `file_manager_drop_outcome_test`.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dev.irondash.engine_context'),
          (_) => Completer<Object?>().future,
        );
  });

  Future<void> pumpBrowser(WidgetTester tester) async {
    await tester.pumpWidget(
      wrapWithDevice(FileManagerPage(client: flipper), device),
    );
    await settle(tester);
    expect(find.text('notes.txt'), findsOneWidget, reason: 'premise: listed');
    flipper.asked.clear();
    flipper.listed.clear();
  }

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.tap(what);
    await settle(tester);
  }

  /// Opens the folder every case moves on to.
  Future<void> openBadusb(WidgetTester tester) async {
    await tap(tester, find.widgetWithText(FileTableRow, 'badusb'));
    expect(find.text('more'), findsOneWidget, reason: 'premise: it is open');
  }

  /// Selects [names]. By way of [folder], because a long press on a file
  /// starts a drag.
  Future<void> select(
    WidgetTester tester,
    String folder,
    List<String> names,
  ) async {
    await tester.longPress(find.widgetWithText(FileTableRow, folder));
    await settle(tester);
    for (final name in [...names, folder]) {
      await tap(tester, find.widgetWithText(FileTableRow, name));
    }
    expect(find.text(l10nGlobal.selectedCount(names.length)), findsOneWidget);
  }

  /// Picks [action] in the menu a right-click on [name] opens.
  Future<void> pick(WidgetTester tester, String name, String action) async {
    await tester.tapAt(
      tester.getCenter(find.text(name)),
      buttons: kSecondaryMouseButton,
    );
    await settle(tester);
    await tap(tester, find.text(action));
  }

  Future<void> delete(WidgetTester tester, String name) async {
    await pick(tester, name, l10nGlobal.commonDelete);
    await tap(tester, find.widgetWithText(TextButton, l10nGlobal.commonDelete));
  }

  Future<void> letGo(WidgetTester tester) async {
    flipper.hold!.complete();
    for (var i = 0; i < 4; i++) {
      await settle(tester);
    }
  }

  List<String> selectedRows(WidgetTester tester) => [
    for (final row in tester.widgetList<FileTableRow>(
      find.byType(FileTableRow),
    ))
      if (row.selected) row.entry.path,
  ];

  group('another folder opened while', () {
    // Made in the test and not in a `setUp`: one made there completes in a zone
    // the test's clock does not run.
    Future<void> pumpHeld(WidgetTester tester) async {
      await pumpBrowser(tester);
      flipper.hold = Completer<void>();
    }

    testWidgets('files are deleted keeps its own', (tester) async {
      await pumpHeld(tester);
      await select(tester, 'badusb', ['a.txt', 'notes.txt']);
      await delete(tester, 'notes.txt');
      expect(flipper.asked, ['delete /ext/a.txt'], reason: 'premise: running');

      await openBadusb(tester);
      await select(tester, 'more', ['notes.txt']);
      await letGo(tester);

      expect(flipper.asked, ['delete /ext/a.txt', 'delete /ext/notes.txt']);
      expect(find.text(l10nGlobal.fmDeletedMany(2)), findsOneWidget);
      expect(selectedRows(tester), ['/ext/badusb/notes.txt']);

      await closeDevice(tester, device);
    });

    testWidgets('files are moved gets none of them', (tester) async {
      await pumpHeld(tester);
      await select(tester, 'badusb', ['a.txt', 'notes.txt']);
      await pick(tester, 'notes.txt', l10nGlobal.fmMove);
      await openBadusb(tester);
      await tap(tester, find.text(l10nGlobal.fmPasteHere));
      expect(flipper.asked, hasLength(1), reason: 'premise: running');

      await tap(tester, find.widgetWithText(FileTableRow, 'more'));
      await letGo(tester);

      expect(flipper.asked, [
        'rename /ext/a.txt /ext/badusb/a.txt',
        'rename /ext/notes.txt /ext/badusb/notes.txt',
      ]);

      await closeDevice(tester, device);
    });

    // A rename cannot go from one storage to another, so these are copied.
    testWidgets('files are moved to another storage gets none', (tester) async {
      flipper.renames = false;
      await pumpHeld(tester);
      await pick(tester, 'b.fap', l10nGlobal.fmMove);
      await openBadusb(tester);
      await tap(tester, find.text(l10nGlobal.fmPasteHere));

      await tap(tester, find.widgetWithText(FileTableRow, 'more'));
      await letGo(tester);

      expect(flipper.asked, contains('write /ext/badusb/b.fap'));
      expect(flipper.asked.where((a) => a.contains('/more/')), isEmpty);

      await closeDevice(tester, device);
    });

    testWidgets('files are moved keeps what was copied in it', (tester) async {
      await pumpHeld(tester);
      await pick(tester, 'b.fap', l10nGlobal.fmMove);
      await openBadusb(tester);
      await tap(tester, find.text(l10nGlobal.fmPasteHere));
      await pick(tester, 'notes.txt', l10nGlobal.fmCopy);
      await letGo(tester);

      expect(
        find.textContaining('${l10nGlobal.fmCopying} notes.txt'),
        findsOneWidget,
      );

      await closeDevice(tester, device);
    });

    testWidgets('icons are indexed is not looked in', (tester) async {
      await pumpHeld(tester);
      await select(tester, 'badusb', ['b.fap', 'c.fap']);
      await pick(tester, 'c.fap', l10nGlobal.fmIndexIcons);
      await openBadusb(tester);
      await letGo(tester);

      expect(flipper.asked, ['read /ext/b.fap', 'read /ext/c.fap']);

      await closeDevice(tester, device);
    });

    // It has a new.txt too.
    testWidgets('a file is made in the first opens no name editor', (
      tester,
    ) async {
      await pumpHeld(tester);
      await tap(tester, find.byIcon(Icons.add));
      await tap(tester, find.text(l10nGlobal.fmNewFile));
      expect(flipper.asked, ['write /ext/new.txt'], reason: 'premise: running');

      await openBadusb(tester);
      await letGo(tester);

      expect(
        find.descendant(
          of: find.byType(FileTableRow),
          matching: find.byType(TextField),
        ),
        findsNothing,
      );

      await closeDevice(tester, device);
    });
  });

  // The old rows stay on screen until the new folder is listed.
  group('while a folder is being opened', () {
    Future<void> startOpening(WidgetTester tester) async {
      await pumpBrowser(tester);
      flipper
        ..slow = '/ext/badusb'
        ..listing = Completer<void>();
      await tap(tester, find.widgetWithText(FileTableRow, 'badusb'));
      expect(flipper.listed, ['/ext/badusb'], reason: 'premise: asked for');
      expect(find.text('b.fap'), findsOneWidget, reason: 'premise: old rows');
    }

    testWidgets('a row on screen is the file it shows', (tester) async {
      await startOpening(tester);
      await delete(tester, 'notes.txt');

      expect(flipper.asked, ['delete /ext/notes.txt']);

      flipper.listing!.complete();
      await closeDevice(tester, device);
    });

    testWidgets('a second tap opens the same one', (tester) async {
      await startOpening(tester);
      await tap(tester, find.widgetWithText(FileTableRow, 'badusb'));
      flipper.listing!.complete();
      await settle(tester);

      expect(find.text('more'), findsOneWidget);

      await closeDevice(tester, device);
    });

    testWidgets('selecting one selects nothing in the new folder', (
      tester,
    ) async {
      await startOpening(tester);
      await select(tester, 'badusb', ['notes.txt']);
      flipper.listing!.complete();
      await settle(tester);

      expect(find.text('more'), findsOneWidget, reason: 'premise: it is open');
      expect(selectedRows(tester), isEmpty);

      await closeDevice(tester, device);
    });
  });

  // Told by the folder an upload lists before it writes. The file is not
  // there, so nothing is written.
  group('another folder opened before an upload starts gets nothing', () {
    const missing = '/gone/a.sub';

    Future<void> outcome(WidgetTester tester) => runUntil(
      tester,
      () => find
          .textContaining(l10nGlobal.fmLocalNotFound(missing))
          .evaluate()
          .isNotEmpty,
      reason: 'the upload has ended',
    );

    for (final (what, action) in [
      ('files', l10nGlobal.fmUploadFiles),
      ('a folder', l10nGlobal.fmUploadFolder),
    ]) {
      testWidgets('while $what are being chosen', (tester) async {
        final gate = Completer<void>();
        final picker = StubFilePicker(
          folder: missing,
          files: [StubPickedFile(path: missing, name: 'a.sub')],
          gate: gate,
        );
        FilePickerPlatform.instance = picker;
        await pumpBrowser(tester);
        await tap(tester, find.byIcon(Icons.add));
        await tap(tester, find.text(action));
        await runUntil(tester, () => picker.calls == 1, reason: 'it is open');

        await openBadusb(tester);
        flipper.listed.clear();
        gate.complete();
        await outcome(tester);

        expect(flipper.listed.first, '/ext');

        await closeDevice(tester, device);
      }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
    }

    testWidgets('while dropped files are being read', (tester) async {
      await pumpBrowser(tester);
      final onFiles = tester
          .widget<FileDropRegion>(find.byType(FileDropRegion))
          .onFiles;
      await openBadusb(tester);
      flipper.listed.clear();
      onFiles(const [missing], 0);
      await outcome(tester);

      expect(flipper.listed.first, '/ext');

      await closeDevice(tester, device);
    });
  });

  test('a download takes the files it was given', () async {
    final ctrl = FileManagerController(client: flipper);
    addTearDown(ctrl.dispose);
    final dest = await io.Directory.systemTemp.createTemp('qunleashed_folder');
    addTearDown(() => dest.delete(recursive: true));
    await ctrl.refresh();
    final notes = ctrl.entries.firstWhere((e) => e.name == 'notes.txt');

    await ctrl.open('/ext/badusb');
    await ctrl.downloadEntriesTo([notes], destDir: dest.path);

    expect(flipper.asked, ['read /ext/notes.txt']);
  });
}
