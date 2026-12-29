import 'dart:io' as io;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/path.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/pages/tools/paint/dolphin_animation.dart';
import 'package:qunleashed/pages/tools/paint/editor/page.dart';
import 'package:qunleashed/pages/tools/paint/editor/widgets/canvas_view.dart';
import 'package:qunleashed/pages/tools/paint/project.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/storage/paths.dart';

import 'documents_root_fakes.dart' show useTempRoot;
import 'firmware_fixture.dart';
import 'pump_until.dart';
import 'view_size.dart';

/// When the files that a case opens were written, long before it.
final _old = DateTime(2000);

/// Where the first edit goes when the editor could not open an animation in
/// full. An edit is saved by itself, and a save deletes every frame file in the
/// folder first, so it must not go to the folder it came from.
void main() {
  late io.Directory folder;
  late io.Directory drafts;
  late Map<String, List<int>> before;

  setUp(() => debugUseDocumentsRoot(useTempRoot()));
  tearDown(() => debugUseDocumentsRoot(null));

  io.File file(String name) => io.File(pathJoin([folder.path, name]));

  Map<String, List<int>> held(io.Directory dir) => {
    for (final f in dir.listSync().whereType<io.File>())
      basename(f.path.replaceAll(r'\', '/')): f.readAsBytesSync(),
  };

  /// The drafts the editor made. The one a case opens is `draft_1`.
  List<io.Directory> newDrafts() => [
    for (final d in drafts.listSync())
      if (d is io.Directory && !d.path.endsWith('draft_1')) d,
  ];

  /// Whether the folder was saved over: this is the last file that a save
  /// writes, after it deleted them all.
  bool saved() {
    final last = file('frame_3.bm').statSync();
    return last.modified.isAfter(_old) &&
        last.size == before['frame_3.bm']!.length;
  }

  /// Opens an animation of four frames after [damage] was done to its folder,
  /// and waits until the page [says] so.
  Future<DeviceController> open(
    WidgetTester tester, {
    required String says,
    void Function()? damage,
    bool draft = false,
  }) async {
    late PaintProject project;
    await tester.runAsync(() async {
      drafts = await PaintDraftStore.draftsDir();
      folder = draft
          ? io.Directory(pathJoin([drafts.path, 'draft_1']))
          : io.Directory(pathJoin([(await appProjectsDirectory()).path, 'A']));
      await writeDolphinFolder(
        folder,
        frames: [
          for (var i = 0; i < 4; i++)
            Uint8List(dolphinFrameWidth * dolphinFrameHeight)..[i] = 1,
        ],
        passiveFrames: 4,
        frameRate: 2,
        duration: 3600,
        activeCycles: 1,
        activeCooldown: 5,
      );
      project = (await PaintProject.scanAll()).single;
    });
    damage?.call();
    before = held(folder);
    for (final f in folder.listSync().whereType<io.File>()) {
      f.setLastModifiedSync(_old);
    }
    final (DeviceController device, _) = mountedDevice();
    sizeView(tester, const Size(1400, 2400));
    await tester.pumpWidget(
      wrapWithDevice(PaintPage(project: project), device),
    );
    await shows(tester, find.textContaining(says));
    return device;
  }

  /// Lets the notification go and ends the case.
  Future<void> end(WidgetTester tester, DeviceController device) async {
    await tester.pump(const Duration(seconds: 10));
    await closeDevice(tester, device);
  }

  /// Opens it, draws on the first frame, and waits until that is [saved].
  Future<void> openAndDraw(
    WidgetTester tester, {
    required String says,
    required bool Function() saved,
    void Function()? damage,
    bool draft = false,
  }) async {
    final device = await open(tester, says: says, damage: damage, draft: draft);
    await tester.tap(find.byType(CanvasView));
    // The save comes 1.2 s after the edit.
    await tester.pump(const Duration(seconds: 2));
    await runUntil(tester, saved, reason: 'the drawing should be saved');
    await end(tester, device);
  }

  group('opened in full, the folder is saved over', () {
    void expectSavedOver() {
      final after = held(folder);
      expect(after.keys, before.keys);
      expect(after['frame_0.bm'], isNot(before['frame_0.bm']));
      expect(after['frame_3.bm'], before['frame_3.bm']);
      expect(newDrafts(), isEmpty);
    }

    testWidgets('a project', (tester) async {
      await openAndDraw(
        tester,
        says: l10nGlobal.paintDolphinImported(4),
        saved: saved,
      );

      expectSavedOver();
    });

    testWidgets('a draft', (tester) async {
      await openAndDraw(
        tester,
        says: l10nGlobal.paintDolphinImported(4),
        saved: saved,
        draft: true,
      );

      expectSavedOver();
    });

    // As the Flipper's own do: the counts are of steps in the order, and a
    // step can show a frame again.
    testWidgets('one with more steps than frame files', (tester) async {
      await openAndDraw(
        tester,
        says: l10nGlobal.paintDolphinImported(4),
        saved: saved,
        damage: () {
          final meta = file('meta.txt');
          meta.writeAsStringSync(
            meta
                .readAsStringSync()
                .replaceFirst('Active frames: 0', 'Active frames: 3')
                .replaceFirst('0 1 2 3', '0 1 2 3 2 1 0'),
          );
        },
      );

      expectSavedOver();
    });
  });

  group('not opened in full, the folder stays and a draft is made', () {
    void damageFrame(int i) => file('frame_$i.bm').writeAsBytesSync([0]);

    for (final (what, says, frames, damage)
        in <(String, String, int, void Function())>[
          (
            'a frame is damaged',
            l10nGlobal.paintProjectIncomplete,
            3,
            () => damageFrame(1),
          ),
          (
            'a frame is missing',
            l10nGlobal.paintProjectIncomplete,
            1,
            () => file('frame_1.bm').deleteSync(),
          ),
          (
            'every frame is damaged',
            l10nGlobal.paintNoValidFrames,
            1,
            () => List.generate(4, damageFrame),
          ),
          (
            'meta.txt cannot be read',
            l10nGlobal.paintImportDolphinFailed(''),
            1,
            () => file('meta.txt').deleteSync(),
          ),
        ]) {
      for (final draft in [false, true]) {
        testWidgets('$what, ${draft ? 'a draft' : 'a project'}', (
          tester,
        ) async {
          await openAndDraw(
            tester,
            says: says,
            saved: () =>
                newDrafts().isNotEmpty &&
                io.File(
                  pathJoin([newDrafts().single.path, 'frame_${frames - 1}.bm']),
                ).existsSync(),
            damage: damage,
            draft: draft,
          );

          expect(held(folder), before);
          expect(held(newDrafts().single), hasLength(frames + 1));
        });
      }
    }
  });

  // The canvas before it was opened is blank, and would be saved over it.
  group('Undo goes back to the animation as it was opened, and stops', () {
    IconButton undo(WidgetTester tester) =>
        tester.widget(find.widgetWithIcon(IconButton, Icons.undo));

    testWidgets('right after opening', (tester) async {
      final device = await open(
        tester,
        says: l10nGlobal.paintDolphinImported(4),
      );

      expect(undo(tester).onPressed, isNull);
      await end(tester, device);
    });

    testWidgets('after a stroke', (tester) async {
      final device = await open(
        tester,
        says: l10nGlobal.paintDolphinImported(4),
      );
      await tester.tap(find.byType(CanvasView));
      await tester.pump();

      await tester.tap(find.byIcon(Icons.undo));
      await tester.pump();
      expect(undo(tester).onPressed, isNull);
      await tester.tap(find.byIcon(Icons.undo), warnIfMissed: false);
      await tester.pump(const Duration(seconds: 2));
      await runUntil(tester, saved, reason: 'the animation should be saved');

      expect(held(folder), before);
      await end(tester, device);
    });
  });

  // Its own only when it is saved over: under its name, a save would replace
  // the frames that did not open.
  for (final (what, name, damage, draft) in <(String, String, bool, bool)>[
    ('a project', 'A', false, false),
    ('a draft', 'animation_4f', false, true),
    ('a project not opened in full', 'animation_3f', true, false),
  ]) {
    testWidgets('the name that Save suggests for $what', (tester) async {
      final device = await open(
        tester,
        says: damage
            ? l10nGlobal.paintProjectIncomplete
            : l10nGlobal.paintDolphinImported(4),
        damage: damage ? () => file('frame_1.bm').writeAsBytesSync([0]) : null,
        draft: draft,
      );
      await tester.tap(find.byIcon(Icons.save_outlined));
      await shows(tester, find.text(l10nGlobal.paintProjectName));

      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(TextField, name),
        ),
        findsOneWidget,
      );
      await end(tester, device);
    });
  }
}
