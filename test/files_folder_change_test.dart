// What a file action does when another folder is opened while it runs (#718),
// and which file it is about.
//
// The page used to join a file's name to the folder on screen right before each
// request, so a delete of several files went on in the folder opened meanwhile:
// it took the files of the same names there, and the Flipper answers "done" for
// a name that is not there at all.
import 'dart:async';
import 'dart:io' as io;

import 'package:file_picker/file_picker.dart';
import 'package:flipperlib/flipperlib.dart' hide File;
import 'package:flipperlib/flipperlib.dart' as fl show File;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:protobuf/protobuf.dart' show GeneratedMessage;
import 'package:qunleashed/components/path.dart';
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
  /// The deletes, renames, reads, writes and app starts asked for, as
  /// `delete /ext/a.txt`.
  final asked = <String>[];

  /// The folders listed.
  final listed = <String>[];

  /// Holds each of those, once it is recorded.
  Completer<void>? hold;

  /// Holds the listing of [slow].
  Completer<void>? listing;
  String? slow;

  /// A path that cannot be listed or asked about.
  String? broken;

  bool renames = true;

  /// A file `/ext` lists as well.
  String? made;

  /// The Flipper in use, and which one each of [asked] went to.
  String active = 'first';
  final askedOf = <String>[];

  Map<String, List<fl.File>> get files => {
    '/ext': [
      dir('badusb'),
      tag('a.txt'),
      tag('b.fap'),
      tag('c.fap'),
      tag('notes.txt'),
      if (made case final name?) tag(name),
    ],
    '/ext/badusb': [
      dir('more'),
      tag('a.txt'),
      tag('New.txt'),
      tag('notes.txt'),
    ],
    '/ext/badusb/more': [tag('deep.txt')],
  };

  /// A task stays with the Flipper it began on, as in flipperlib.
  @override
  Future<T> runTask<T>(
    FlipperRequestPriority priority,
    Future<T> Function() body,
  ) => runZoned(body, zoneValues: {#flipper: Zone.current[#flipper] ?? active});

  @override
  List<Main> framesFor(Main request) {
    if (request.hasStorageListRequest()) {
      return [listingOf(files, request.storageListRequest.path)];
    }
    if (request.hasStorageStatRequest()) {
      final path = request.storageStatRequest.path;
      if (path == broken) throw StateError('no such folder');
      // A name in another case is the same file to the card.
      final there = files[dirname(path)]!.any(
        (f) => f.name.toLowerCase() == basename(path).toLowerCase(),
      );
      if (!there) throw FlipperRpcStorageNotExistException(request);
    }
    return const [];
  }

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
      if (path == broken) throw StateError('no such folder');
    }
    return super.callRpc(request, pick, timeout: timeout, onFrame: onFrame);
  }

  Future<void> _ask(String what) async {
    asked.add(what);
    askedOf.add(Zone.current[#flipper] as String? ?? active);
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
    } else if (request.hasAppStartRequest()) {
      await _ask('start ${request.appStartRequest.name}');
      throw StateError('not started');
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

  /// Opens `badusb`.
  Future<void> openBadusb(WidgetTester tester) async {
    await tap(tester, find.widgetWithText(FileTableRow, 'badusb'));
    expect(find.text('more'), findsOneWidget, reason: 'premise: it is open');
  }

  /// Taps `badusb`, which the Flipper is still listing. The old rows stay on
  /// screen until it has.
  Future<void> startOpening(WidgetTester tester) async {
    await pumpBrowser(tester);
    flipper
      ..slow = '/ext/badusb'
      ..listing = Completer<void>();
    await tap(tester, find.widgetWithText(FileTableRow, 'badusb'));
    expect(flipper.listed, ['/ext/badusb'], reason: 'premise: asked for');
    expect(find.text('b.fap'), findsOneWidget, reason: 'premise: old rows');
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

  /// Opens the folder in `badusb`.
  Future<void> openMore(WidgetTester tester) async {
    await tap(tester, find.widgetWithText(FileTableRow, 'more'));
    expect(
      find.text('deep.txt'),
      findsOneWidget,
      reason: 'premise: it is open',
    );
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

  /// Where a file is renamed, in its row.
  final nameEditor = find.descendant(
    of: find.byType(FileTableRow),
    matching: find.byType(TextField),
  );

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

    // The same paths, on another Flipper.
    testWidgets('and another Flipper gets none of it', (tester) async {
      await pumpHeld(tester);
      await select(tester, 'badusb', ['a.txt', 'notes.txt']);
      await delete(tester, 'notes.txt');
      flipper.active = 'second';
      await letGo(tester);
      expect(flipper.askedOf, ['first', 'first']);

      flipper
        ..active = 'first'
        ..askedOf.clear()
        ..hold = Completer<void>();
      await select(tester, 'badusb', ['a.txt', 'notes.txt']);
      await pick(tester, 'notes.txt', l10nGlobal.fmMove);
      await openBadusb(tester);
      await tap(tester, find.text(l10nGlobal.fmPasteHere));
      flipper.active = 'second';
      await letGo(tester);
      expect(flipper.askedOf, ['first', 'first']);

      await closeDevice(tester, device);
    });

    testWidgets('files are moved gets none of them', (tester) async {
      await pumpHeld(tester);
      await select(tester, 'badusb', ['a.txt', 'notes.txt']);
      await pick(tester, 'notes.txt', l10nGlobal.fmMove);
      await openBadusb(tester);
      await tap(tester, find.text(l10nGlobal.fmPasteHere));
      expect(flipper.asked, hasLength(1), reason: 'premise: running');

      await openMore(tester);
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

      await openMore(tester);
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

    testWidgets('files are downloaded keeps what is selected in it', (
      tester,
    ) async {
      final gate = Completer<void>();
      FilePickerPlatform.instance = StubFilePicker(gate: gate);
      await pumpBrowser(tester);
      await select(tester, 'badusb', ['a.txt', 'notes.txt']);
      await pick(tester, 'notes.txt', l10nGlobal.fmDownload);
      await openBadusb(tester);
      await select(tester, 'more', ['notes.txt']);
      gate.complete();
      await settle(tester);

      expect(selectedRows(tester), ['/ext/badusb/notes.txt']);

      await closeDevice(tester, device);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  });

  group('while a folder is being opened', () {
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
      expect(flipper.listed, ['/ext/badusb'], reason: 'and lists it once');

      await closeDevice(tester, device);
    });

    testWidgets('selecting one ends with the row', (tester) async {
      await startOpening(tester);
      await select(tester, 'badusb', ['notes.txt']);
      flipper.listing!.complete();
      await settle(tester);

      expect(find.text('more'), findsOneWidget, reason: 'premise: it is open');
      expect(selectedRows(tester), isEmpty);
      expect(find.text(l10nGlobal.selectedCount(1)), findsNothing);

      await closeDevice(tester, device);
    });

    testWidgets('a row renamed stays in its folder', (tester) async {
      await startOpening(tester);
      await pick(tester, 'notes.txt', l10nGlobal.fmRename);
      await tester.enterText(nameEditor, 'better.txt');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);

      expect(flipper.asked, ['rename /ext/notes.txt /ext/better.txt']);

      flipper.listing!.complete();
      await closeDevice(tester, device);
    });

    testWidgets('a row cut is the file it shows', (tester) async {
      await startOpening(tester);
      await pick(tester, 'notes.txt', l10nGlobal.fmMove);
      flipper.listing!.complete();
      await settle(tester);
      await tap(tester, find.text(l10nGlobal.fmPasteHere));

      expect(flipper.asked, ['rename /ext/notes.txt /ext/badusb/notes.txt']);

      await closeDevice(tester, device);
    });

    testWidgets('a row tapped is the file it shows', (tester) async {
      await startOpening(tester);
      await tap(tester, find.widgetWithText(FileTableRow, 'notes.txt'));
      await tap(tester, find.widgetWithText(FileTableRow, 'b.fap'));

      expect(flipper.asked, ['read /ext/notes.txt', 'start /ext/b.fap']);

      flipper.listing!.complete();

      await closeDevice(tester, device);
    });
  });

  group('a new file takes no name that is taken', () {
    Future<void> newFile(WidgetTester tester) async {
      await tap(tester, find.byIcon(Icons.add));
      await tap(tester, find.text(l10nGlobal.fmNewFile));
    }

    testWidgets('while its folder is being opened', (tester) async {
      await startOpening(tester);
      await newFile(tester);
      flipper.listing!.complete();
      await settle(tester);

      expect(flipper.asked, ['write /ext/badusb/new1.txt']);

      await closeDevice(tester, device);
    });

    testWidgets('by a file that is searched past', (tester) async {
      await pumpBrowser(tester);
      await openBadusb(tester);
      await tester.enterText(find.byType(TextField), 'notes');
      await settle(tester);
      expect(find.text('New.txt'), findsNothing, reason: 'premise: left out');
      await newFile(tester);

      expect(flipper.asked, ['write /ext/badusb/new1.txt']);

      await closeDevice(tester, device);
    });

    testWidgets('and is not made when that is unknown', (tester) async {
      await pumpBrowser(tester);
      flipper.broken = '/ext/new.txt';
      await newFile(tester);

      expect(flipper.asked, isEmpty);
      expect(
        find.textContaining(l10nGlobal.fmCreateFileFailed),
        findsOneWidget,
      );

      await closeDevice(tester, device);
    });

    testWidgets('and opens no name editor once its folder is left', (
      tester,
    ) async {
      await pumpBrowser(tester);
      flipper.hold = Completer<void>();
      await newFile(tester);
      expect(flipper.asked, ['write /ext/new.txt'], reason: 'premise: running');
      await openBadusb(tester);
      await letGo(tester);
      expect(nameEditor, findsNothing);

      flipper.made = 'new.txt';
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.text('new.txt'), findsOneWidget, reason: 'premise: back');
      expect(nameEditor, findsNothing);

      await closeDevice(tester, device);
    });
  });

  // The Flipper refuses the rename, and the copy that follows it ended with a
  // delete of the folder and everything in it, the copy too.
  testWidgets('a folder moved into itself stays', (tester) async {
    await pumpBrowser(tester);
    flipper.renames = false;
    await pick(tester, 'badusb', l10nGlobal.fmMove);
    await openBadusb(tester);
    await tap(tester, find.text(l10nGlobal.fmPasteHere));

    expect(flipper.asked, ['rename /ext/badusb /ext/badusb/badusb']);
    expect(
      find.text(
        l10nGlobal.fmFailedBecause(
          l10nGlobal.fmMoveFailedCount(1),
          l10nGlobal.fmMoveIntoItself,
        ),
      ),
      findsOneWidget,
    );

    await closeDevice(tester, device);
  });

  // Told by the folder an upload lists before it writes. The file does not
  // exist on this computer, so nothing is written.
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

  group('with another folder open', () {
    late FileManagerController ctrl;
    late io.Directory local;

    setUp(() {
      ctrl = FileManagerController(client: flipper);
      addTearDown(ctrl.dispose);
      local = useTempRoot();
    });

    RemoteEntry entry(String name) =>
        ctrl.entries.firstWhere((e) => e.name == name);

    test('a download takes the files it was given', () async {
      await ctrl.refresh();
      final notes = entry('notes.txt');
      await ctrl.open('/ext/badusb');
      flipper.hold = Completer<void>();
      final done = ctrl.downloadEntriesTo([notes], destDir: local.path);
      await pumpEventQueue();

      expect(flipper.asked, ['read /ext/notes.txt']);
      // The row on screen has the same name.
      expect(ctrl.entryProgress(entry('notes.txt').path), isNull);
      expect(ctrl.entryProgress(notes.path), isNotNull);

      flipper.hold!.complete();
      expect(await done, 0);
    });

    test('an upload is written where it was sent', () async {
      final file = io.File('${local.path}/a.sub');
      await file.writeAsString('x');
      await ctrl.open('/ext/badusb');
      await ctrl.uploadLocal([file.path], into: '/ext');

      expect(flipper.asked, ['write /ext/a.sub']);
    });

    test('a file arriving over a listed one is one row', () async {
      final file = io.File('${local.path}/a.txt');
      await file.writeAsString('x');
      await ctrl.refresh();
      flipper.hold = Completer<void>();
      final done = ctrl.uploadLocal([file.path], into: '/ext');
      await pumpEventQueue(times: 200);
      expect(flipper.asked, ['write /ext/a.txt'], reason: 'premise: running');

      expect(ctrl.entries.where((e) => e.name == 'a.txt'), hasLength(1));

      flipper.hold!.complete();
      await done;
    });

    test('a folder that cannot be listed fails the download', () async {
      await ctrl.refresh();
      flipper.broken = '/ext/badusb/more';

      expect(
        await ctrl.downloadEntriesTo([entry('badusb')], destDir: local.path),
        1,
      );
      expect(flipper.asked, contains('read /ext/badusb/notes.txt'));
      expect(ctrl.lastFailure, contains('no such folder'));
    });

    test('so does one that cannot be made on this computer', () async {
      await ctrl.refresh();
      await io.File('${local.path}/badusb').writeAsString('in the way');

      expect(
        await ctrl.downloadEntriesTo([entry('badusb')], destDir: local.path),
        1,
      );
      expect(flipper.asked, isEmpty);
    });
  });
}
