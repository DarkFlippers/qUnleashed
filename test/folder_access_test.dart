// A picked folder stays open to the app until its work there is done, and is
// given back then. #707.
//
// iOS lets the app into a folder outside its own storage only between a start
// and a stop. The start is `ios/Runner/FolderPicker.swift`'s, before it answers
// the path; the stop is `withPickedFolder`'s. One that came too early would fail
// the upload or the save that is still running, so each case looks at what had
// been done at the moment it came.
import 'dart:async';
import 'dart:io' as io;

import 'package:file_picker/file_picker.dart';
import 'package:flipperlib/flipperlib.dart' hide File;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/archive/category.dart';
import 'package:qunleashed/components/folder_pick.dart';
import 'package:qunleashed/components/selection.dart';
import 'package:qunleashed/pages/archive/browser/page.dart';
import 'package:qunleashed/pages/archive/overview/category/category_page.dart';
import 'package:qunleashed/pages/tools/paint/editor/page.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'archive_fakes.dart';
import 'documents_root_fakes.dart';
import 'firmware_fixture.dart';
import 'picker_fakes.dart';
import 'view_size.dart';

/// Records the paths written on it, once each write is over.
class _Flipper extends FolderAndFileFlipper {
  final written = <String>[];

  /// Fails the next task before it starts, which ends the upload in a throw.
  bool refusing = false;

  @override
  Future<T> runTask<T>(
    FlipperRequestPriority priority,
    Future<T> Function() body,
  ) {
    if (!refusing) return body();
    refusing = false;
    return Future.error(StateError('no space left'));
  }

  @override
  List<Main> framesFor(Main request) => request.hasStorageReadRequest()
      ? [contentsOf('notes')]
      : super.framesFor(request);

  @override
  Future<List<Main>> callRpcFramesMulti(
    Future<void> Function(Future<void> Function(Main frame) sendFrame) send, {
    Duration timeout = const Duration(seconds: 8),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
    void Function(Main frame)? onFrame,
    bool retainFrames = true,
    bool interleavable = false,
  }) async {
    final paths = <String>{};
    final frames = await super.callRpcFramesMulti(
      (_) => send((frame) async {
        if (frame.hasStorageWriteRequest()) {
          paths.add(frame.storageWriteRequest.path);
        }
      }),
    );
    written.addAll(paths);
    return frames;
  }
}

/// Has `door.nfc`, as the phone does, so the archive shows it.
class _Synced with FlipperRpcFake, ArchiveRpcFake {
  @override
  List<Main> framesFor(Main request) => [
    if (request.hasStorageListRequest())
      listingOf({
        '/ext/nfc': [tag('door.nfc')],
      }, request.storageListRequest.path),
  ];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  // For all of them: Pixel Draw saves a draft in the documents folder by itself.
  useTempArchiveRoot('folder_access');

  final iOS = TargetPlatformVariant.only(TargetPlatform.iOS);

  late io.Directory folder;

  /// The folders given back, each with what [done] answered at that moment.
  late List<(String, Object?)> released;

  setUp(() {
    folder = usableUnder(useTempRoot(), 'picked');
    released = [];
    SharedPreferences.setMockInitialValues(const {});
    holdDragAndDropPlugin();
  });

  void pickAnswers(Object? Function() done, {Completer<void>? gate}) =>
      answerFolderPick(
        channel: iosFolderPickChannel,
        path: folder.path,
        gate: gate,
        onRelease: (path) => released.add((path, done())),
      );

  /// The files in [folder] and its subfolders that have something in them: one
  /// that is only just being written is empty.
  List<String> saved() => [
    for (final file in folder.listSync(recursive: true).whereType<io.File>())
      if (file.lengthSync() > 0)
        file.uri.path.substring(folder.uri.path.length),
  ]..sort();

  Future<void> untilReleased(WidgetTester tester) => runUntil(
    tester,
    () => released.isNotEmpty,
    reason: 'the folder is given back',
  );

  group('the file browser', () {
    late _Flipper flipper;

    setUp(() => flipper = _Flipper());

    /// Opens the browser, and answers what takes it down.
    Future<Future<void> Function()> open(WidgetTester tester) async {
      final (device, _) = mountedDevice();
      await tester.pumpWidget(
        wrapWithDevice(FileManagerPage(client: flipper), device),
      );
      await settle(tester);
      return () => closeDevice(tester, device);
    }

    Future<void> uploadFolder(WidgetTester tester) async {
      io.File('${folder.path}/a.sub').writeAsStringSync('one');
      io.File('${usableUnder(folder, 'more').path}/b.sub')
          .writeAsStringSync('two');
      await tester.tap(find.byIcon(Icons.add));
      await settle(tester);
      await tester.tap(find.text(l10nGlobal.fmUploadFolder));
      await settle(tester);
    }

    Future<void> downloadNotes(WidgetTester tester) async {
      await tester.tapAt(
        tester.getCenter(find.text('notes.txt')),
        buttons: kSecondaryMouseButton,
      );
      await settle(tester);
      await tester.tap(find.text(l10nGlobal.fmDownload));
      await settle(tester);
    }

    testWidgets('keeps a folder until all of it is uploaded', (tester) async {
      pickAnswers(() => flipper.written.length);
      final close = await open(tester);
      await uploadFolder(tester);
      await untilReleased(tester);

      expect(
        flipper.written,
        unorderedEquals(['/ext/picked/a.sub', '/ext/picked/more/b.sub']),
      );
      expect(released, [(folder.path, 2)]);

      await close();
    }, variant: iOS);

    for (final (what, fail) in [
      (
        'whose files did not upload',
        () => flipper.writeFailure = StateError('no space left'),
      ),
      ('whose upload did not start', () => flipper.refusing = true),
    ]) {
      testWidgets('gives back a folder $what', (tester) async {
        pickAnswers(() => null);
        final close = await open(tester);
        fail();
        await uploadFolder(tester);
        await untilReleased(tester);

        expect(find.textContaining('no space left'), findsOneWidget);
        expect(released, [(folder.path, null)]);

        await close();
      }, variant: iOS);
    }

    for (final (what, start) in [
      ('upload', uploadFolder),
      ('download', downloadNotes),
    ]) {
      testWidgets('gives back a folder it is no longer there to $what', (
        tester,
      ) async {
        final gate = Completer<void>();
        pickAnswers(() => null, gate: gate);
        final close = await open(tester);
        await start(tester);
        final before = saved();
        await close();
        gate.complete();
        await untilReleased(tester);

        expect(flipper.written, isEmpty);
        expect(saved(), before);
        expect(released, [(folder.path, null)]);
      }, variant: iOS);
    }

    testWidgets('keeps a folder until the download is in it', (tester) async {
      pickAnswers(saved);
      final close = await open(tester);
      await downloadNotes(tester);
      await untilReleased(tester);

      expect(released.single.$2, ['notes.txt']);

      await close();
    }, variant: iOS);
  });

  group('a category', () {
    testWidgets('keeps a folder until its files are saved', (tester) async {
      pickAnswers(saved);
      final mounted = await mountArchivePage(
        tester,
        client: _Synced(),
        seed: (storage) async {
          final dir = storage.categoryDir(
            archiveTestDevice,
            ArchiveCategory.nfc,
          )..createSync(recursive: true);
          io.File('${dir.path}/door.nfc').writeAsStringSync('Filetype: x\n');
        },
        page: (controller, sortSettings) => CategoryPage(
          controller: controller,
          sortSettings: sortSettings,
          category: ArchiveCategory.nfc,
        ),
      );
      (tester.state(find.byType(CategoryPage)) as ListSelection<CategoryPage>)
          .enterSelection(
            mounted.controller.keysFor(ArchiveCategory.nfc).single.id,
          );
      await settle(tester);
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await settle(tester);
      await tester.tap(find.text(l10nGlobal.fmDownload));
      await untilReleased(tester);

      expect(released.single.$2, ['door.nfc']);
    }, variant: iOS);
  });

  group('Pixel Draw', () {
    /// Exports [frames] frames through the menu's [entry], as `otter`.
    Future<Future<void> Function()> export(
      WidgetTester tester,
      String entry, {
      int frames = 1,
    }) async {
      sizeView(tester, const Size(1400, 2400));
      final (device, _) = mountedDevice();
      await tester.pumpWidget(wrapWithDevice(const PaintPage(), device));
      await tester.pumpAndSettle();
      for (var i = 1; i < frames; i++) {
        await tester.tap(find.byIcon(Icons.add).first);
        await tester.pumpAndSettle();
      }
      await tester.tap(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.byType(PopupMenuButton<int>),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10nGlobal.paintExport));
      await tester.pumpAndSettle();
      await tester.tap(find.text(entry));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'otter');
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(l10nGlobal.commonSave),
        ),
      );
      await untilReleased(tester);
      return () => closeDevice(tester, device);
    }

    for (final (what, entry, frames, files) in [
      ('a picture', () => l10nGlobal.paintExportPngTitle, 1, ['otter.png']),
      (
        'an animation',
        () => l10nGlobal.paintExportDolphinTitle,
        1,
        ['otter/frame_0.bm', 'otter/meta.txt'],
      ),
      ('a GIF', () => l10nGlobal.paintExportGifTitle, 2, ['otter.gif']),
    ]) {
      testWidgets('keeps a folder until $what is in it', (tester) async {
        pickAnswers(saved);
        final close = await export(tester, entry(), frames: frames);

        expect(released.single.$2, files);

        await close();
      }, variant: iOS);

      testWidgets('gives back a folder $what cannot be saved in', (
        tester,
      ) async {
        // In the way of what is written, whichever kind it is.
        final name = files.first.split('/').first;
        name == 'otter'
            ? io.File('${folder.path}/$name').writeAsStringSync('taken')
            : io.Directory('${folder.path}/$name').createSync();
        pickAnswers(() => null);
        final close = await export(tester, entry(), frames: frames);
        await tester.pump();

        expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);
        expect(released, [(folder.path, null)]);

        await close();
      }, variant: iOS);
    }
  });

  testWidgets(
    'elsewhere nothing was opened, so nothing is given back',
    (tester) async {
      for (final channel in [folderPickChannel, iosFolderPickChannel]) {
        answerFolderPick(
          channel: channel,
          path: folder.path,
          onRelease: (path) => released.add((path, null)),
        );
      }
      FilePickerPlatform.instance = StubFilePicker(folder: folder.path);
      String? used;
      await tester.pumpWidget(const SizedBox());
      await withPickedFolder(
        tester.element(find.byType(SizedBox)),
        what: '[Test] a folder pick',
        dialogTitle: '',
        place: PickerPlace.disk,
        use: (path) async => used = path,
      );
      await tester.pump();

      expect(used, folder.path);
      expect(released, isEmpty);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.windows,
      TargetPlatform.macOS,
      TargetPlatform.linux,
    }),
  );
}
