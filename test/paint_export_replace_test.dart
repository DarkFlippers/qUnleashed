import 'dart:io' as io;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/path.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/pages/tools/paint/editor/page.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/storage/paths.dart';

import 'documents_root_fakes.dart' show useTempRoot;
import 'firmware_fixture.dart';
import 'picker_fakes.dart';
import 'pump_until.dart';
import 'view_size.dart';

/// An export must not replace what is in the chosen folder unless the user
/// agreed to it.
void main() {
  late io.Directory chosen;

  setUp(() {
    // The editor saves a draft there by itself.
    debugUseDocumentsRoot(useTempRoot());
    addTearDown(() => debugUseDocumentsRoot(null));
    chosen = io.Directory.systemTemp.createTempSync('paint_export');
    addTearDown(() => chosen.deleteSync(recursive: true));
    answerFolderPick(path: chosen.path);
  });

  /// Everything in the chosen folder, by its path in there.
  Map<String, String> held() => {
    for (final f in chosen.listSync(recursive: true).whereType<io.File>())
      f.path.substring(chosen.path.length + 1).replaceAll(r'\', '/'):
          String.fromCharCodes(f.readAsBytesSync()),
  };

  void put(String path) => io.File('${chosen.path}/$path')
    ..createSync(recursive: true)
    ..writeAsStringSync('an earlier one');

  /// Types [name] into the prompt that is up.
  Future<void> name(WidgetTester tester, String name) async {
    await tester.enterText(find.byType(TextField), name);
    await tester.tap(find.text(l10nGlobal.commonSave));
    await tester.pump();
  }

  /// Picks [entry] in the export menu, up to the prompt for a name.
  Future<void> pressExport(WidgetTester tester, String entry) async {
    await tester.tap(find.byIcon(Icons.adaptive.more));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10nGlobal.paintExport));
    await tester.pumpAndSettle();
    await tester.tap(find.text(entry));
    await tester.pumpAndSettle();
  }

  /// Exports a new drawing of [frames] frames as "otter", up to the pick of
  /// the folder.
  Future<DeviceController> export(
    WidgetTester tester,
    String entry, {
    required int frames,
  }) async {
    final (DeviceController device, _) = mountedDevice();
    sizeView(tester, const Size(1400, 2400));
    await tester.pumpWidget(wrapWithDevice(const PaintPage(), device));
    await tester.pumpAndSettle();
    for (var i = 1; i < frames; i++) {
      await tester.tap(find.byIcon(Icons.add).first);
      await tester.pumpAndSettle();
    }
    await pressExport(tester, entry);
    await name(tester, 'otter');
    return device;
  }

  Future<void> end(WidgetTester tester, DeviceController device) async {
    await tester.pump(const Duration(seconds: 10));
    await closeDevice(tester, device);
  }

  for (final (what, entry, frames, extension, files, said)
      in <
        (
          String,
          String,
          int,
          String,
          List<String> Function(String name),
          String Function(String path),
        )
      >[
        (
          'a picture',
          l10nGlobal.paintExportPngTitle,
          1,
          '.png',
          (name) => ['$name.png'],
          l10nGlobal.paintSavedTo,
        ),
        (
          'a GIF',
          l10nGlobal.paintExportGifTitle,
          2,
          '.gif',
          (name) => ['$name.gif'],
          l10nGlobal.paintSavedTo,
        ),
        (
          'an animation',
          l10nGlobal.paintExportDolphinTitle,
          1,
          '',
          (name) => ['$name/frame_0.bm', '$name/meta.txt'],
          l10nGlobal.paintDolphinExported,
        ),
      ]) {
    group(what, () {
      Finder saved(String name) =>
          find.text(said(pathJoin([chosen.path, '$name$extension'])));

      testWidgets('is exported without a question to a free name', (
        tester,
      ) async {
        final device = await export(tester, entry, frames: frames);
        await shows(tester, saved('otter'));

        expect(held().keys, unorderedEquals(files('otter')));
        await end(tester, device);
      });

      testWidgets('replaces an earlier one when the user agrees', (
        tester,
      ) async {
        files('otter').forEach(put);
        final device = await export(tester, entry, frames: frames);
        await shows(
          tester,
          find.text(l10nGlobal.paintExportReplaceTitle('otter$extension')),
        );
        expect(held().values.toSet(), {'an earlier one'});

        await tester.tap(find.text(l10nGlobal.fmConflictReplace));
        await shows(tester, saved('otter'));

        expect(held().keys, unorderedEquals(files('otter')));
        expect(held().values, isNot(contains('an earlier one')));
        await end(tester, device);
      });

      testWidgets('takes another name when they do not', (tester) async {
        files('otter').forEach(put);
        final before = held();
        final device = await export(tester, entry, frames: frames);
        await shows(
          tester,
          find.text(l10nGlobal.paintExportReplaceTitle('otter$extension')),
        );

        await tester.tap(find.text(l10nGlobal.commonCancel));
        await shows(tester, find.text(l10nGlobal.paintProjectName));
        expect(find.widgetWithText(TextField, 'otter'), findsOneWidget);
        await name(tester, 'beaver');
        await shows(tester, saved('beaver'));

        final after = held();
        for (final MapEntry(:key, :value) in before.entries) {
          expect(after.remove(key), value);
        }
        expect(after.keys, unorderedEquals(files('beaver')));
        await end(tester, device);
      });
    });
  }

  testWidgets('the other name is asked about too, and offered next time', (
    tester,
  ) async {
    ['otter.png', 'beaver.png'].forEach(put);
    final entry = l10nGlobal.paintExportPngTitle;
    final device = await export(tester, entry, frames: 1);
    for (final (taken, other) in [('otter', 'beaver'), ('beaver', 'mole')]) {
      await shows(
        tester,
        find.text(l10nGlobal.paintExportReplaceTitle('$taken.png')),
      );
      await tester.tap(find.text(l10nGlobal.commonCancel));
      await shows(tester, find.text(l10nGlobal.paintProjectName));
      await name(tester, other);
    }
    final path = pathJoin([chosen.path, 'mole.png']);
    await shows(tester, find.text(l10nGlobal.paintSavedTo(path)));

    await pressExport(tester, entry);

    expect(find.widgetWithText(TextField, 'mole'), findsOneWidget);
    await end(tester, device);
  });
}
