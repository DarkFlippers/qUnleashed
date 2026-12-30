import 'dart:async' show unawaited;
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

/// Save must not replace another project unless the user agreed to it: a save
/// deletes every frame file in the folder first.
void main() {
  late io.Directory projects;

  setUp(() => debugUseDocumentsRoot(useTempRoot()));
  tearDown(() => debugUseDocumentsRoot(null));

  Map<String, List<int>> held(String name) => {
    for (final f in io.Directory(
      pathJoin([projects.path, name]),
    ).listSync().whereType<io.File>())
      basename(f.path.replaceAll(r'\', '/')): f.readAsBytesSync(),
  };

  List<String> names() => [
    for (final d in projects.listSync()) basename(d.path.replaceAll(r'\', '/')),
  ]..sort();

  /// An animation of [frames] frames in [root], none of them blank.
  Future<void> animation(io.Directory root, String name, {int frames = 2}) =>
      writeDolphinFolder(
        io.Directory(pathJoin([root.path, name])),
        frames: [
          for (var i = 0; i < frames; i++)
            Uint8List(dolphinFrameWidth * dolphinFrameHeight)..[i] = 1,
        ],
        passiveFrames: frames,
        frameRate: 2,
        duration: 3600,
        activeCycles: 1,
        activeCooldown: 5,
      );

  /// Opens the editor on what [prepare] answers, or on a new drawing.
  Future<DeviceController> open(
    WidgetTester tester, {
    Future<PaintProject?> Function()? prepare,
  }) async {
    PaintProject? project;
    await tester.runAsync(() async {
      projects = await appProjectsDirectory();
      project = await prepare?.call();
    });
    final (DeviceController device, _) = mountedDevice();
    sizeView(tester, const Size(1400, 2400));
    await tester.pumpWidget(
      wrapWithDevice(PaintPage(project: project), device),
    );
    if (project case PaintProject(:final frameCount)) {
      await shows(
        tester,
        find.text(l10nGlobal.paintDolphinImported(frameCount)),
      );
    } else {
      await tester.pumpAndSettle();
    }
    return device;
  }

  Future<DeviceController> pressSave(
    WidgetTester tester, {
    required Future<PaintProject?> Function() prepare,
  }) async {
    final device = await open(tester, prepare: prepare);
    await tester.tap(find.byIcon(Icons.save_outlined));
    await shows(tester, find.text(l10nGlobal.paintProjectName));
    return device;
  }

  /// The name that the prompt holds.
  String offered(WidgetTester tester) =>
      tester.widget<TextField>(find.byType(TextField)).controller!.text;

  Future<void> confirm(WidgetTester tester) async {
    await tester.tap(find.text(l10nGlobal.commonSave));
    await tester.pump();
  }

  Future<void> end(WidgetTester tester, DeviceController device) async {
    await tester.pump(const Duration(seconds: 10));
    await closeDevice(tester, device);
  }

  testWidgets('a second new drawing is not saved over the first', (
    tester,
  ) async {
    final device = await pressSave(
      tester,
      prepare: () async {
        await animation(projects, 'drawing');
        await animation(projects, 'drawing_2');
        return null;
      },
    );
    final before = held('drawing');
    expect(offered(tester), 'drawing_3');

    await confirm(tester);
    await shows(tester, find.text(l10nGlobal.paintSaved('drawing_3')));

    expect(names(), ['drawing', 'drawing_2', 'drawing_3']);
    expect(held('drawing'), before);
    await end(tester, device);
  });

  group('a name that is taken is asked about', () {
    /// A new drawing, saved under the name of a project that is there.
    Future<DeviceController> typeTaken(WidgetTester tester) async {
      final device = await pressSave(
        tester,
        prepare: () async {
          await animation(projects, 'otter');
          return null;
        },
      );
      await tester.enterText(find.byType(TextField), 'otter');
      await confirm(tester);
      await shows(tester, find.text(l10nGlobal.paintReplaceMessage('otter')));
      return device;
    }

    testWidgets('and stays when the user does not agree', (tester) async {
      final device = await typeTaken(tester);
      final before = held('otter');

      await tester.tap(find.text(l10nGlobal.commonCancel));
      // Back to the name, to type another one.
      await shows(tester, find.text(l10nGlobal.paintProjectName));
      expect(offered(tester), 'otter');
      await tester.enterText(find.byType(TextField), 'beaver');
      await confirm(tester);
      await shows(tester, find.text(l10nGlobal.paintSaved('beaver')));

      expect(names(), ['beaver', 'otter']);
      expect(held('otter'), before);
      await end(tester, device);
    });

    testWidgets('and is replaced when they do', (tester) async {
      final device = await typeTaken(tester);

      await tester.tap(find.text(l10nGlobal.fmConflictReplace));
      await shows(tester, find.text(l10nGlobal.paintSaved('otter')));

      // The blank drawing, and not the two frames that were there.
      expect(held('otter').keys, unorderedEquals(['frame_0.bm', 'meta.txt']));
      await end(tester, device);
    });

    // An animation from the Flipper is kept in another folder, so its own name
    // can be another project's here.
    testWidgets('also when it is the name of the animation from the Flipper', (
      tester,
    ) async {
      final device = await pressSave(
        tester,
        prepare: () async {
          await animation(projects, 'L1_Tv');
          await animation(
            await appDolphinAnimationsDirectory(),
            'L1_Tv',
            frames: 3,
          );
          return (await PaintProject.scanAll()).singleWhere(
            (p) => p.frameCount == 3,
          );
        },
      );
      expect(offered(tester), 'L1_Tv');

      await confirm(tester);
      await shows(tester, find.text(l10nGlobal.paintReplaceMessage('L1_Tv')));

      expect(held('L1_Tv'), hasLength(3));
      await end(tester, device);
    });
  });

  testWidgets('a project is saved to its own folder without a question', (
    tester,
  ) async {
    final device = await pressSave(
      tester,
      prepare: () async {
        await animation(projects, 'otter');
        return (await PaintProject.scanAll()).single;
      },
    );
    expect(offered(tester), 'otter');

    await confirm(tester);
    await shows(tester, find.text(l10nGlobal.paintSaved('otter')));

    expect(names(), ['otter']);
    await end(tester, device);
  });

  // Windows, macOS and Android take both names for one folder. Elsewhere it is
  // a free name.
  testWidgets('nor is it when only the case of its name changed', (
    tester,
  ) async {
    final device = await pressSave(
      tester,
      prepare: () async {
        await animation(projects, 'otter');
        return (await PaintProject.scanAll()).single;
      },
    );
    await tester.enterText(find.byType(TextField), 'Otter');

    await confirm(tester);
    await shows(tester, find.text(l10nGlobal.paintSaved('Otter')));

    await end(tester, device);
  });

  // The folders are looked at before the prompt is up, so there is a moment
  // to press something else.
  group('Close', () {
    /// A new drawing with a stroke, so that Close has a draft to write first.
    Future<DeviceController> drawing(WidgetTester tester) async {
      final device = await open(tester);
      await tester.tap(find.byType(CanvasView));
      await tester.pump();
      return device;
    }

    Future<void> closes(WidgetTester tester) => runUntil(
      tester,
      () => find.byType(PaintPage).evaluate().isEmpty,
      reason: 'the editor should close',
      frame: const Duration(milliseconds: 20),
    );

    for (final (what, taps) in [
      ('right after Save', [Icons.save_outlined, Icons.arrow_back]),
      ('right before Save', [Icons.arrow_back, Icons.save_outlined]),
      ('right before the menu', [Icons.arrow_back, Icons.adaptive.more]),
    ]) {
      testWidgets('pressed $what closes the editor', (tester) async {
        final device = await drawing(tester);

        for (final icon in taps) {
          await tester.tap(find.byIcon(icon));
        }
        await closes(tester);
        await runTurns(tester);

        expect(find.text(l10nGlobal.paintProjectName), findsNothing);
        expect(find.text(l10nGlobal.paintExport), findsNothing);
        await end(tester, device);
      });
    }

    // Nothing to write, so the page slides out while Save still looks at the
    // folders.
    testWidgets('leaves no prompt behind on a drawing without changes', (
      tester,
    ) async {
      final device = await open(tester);

      await tester.tap(find.byIcon(Icons.save_outlined));
      await tester.tap(find.byIcon(Icons.arrow_back));
      await closes(tester);
      await runTurns(tester);

      expect(find.text(l10nGlobal.paintProjectName), findsNothing);
      await end(tester, device);
    });

    testWidgets('leaves a file that another app opened meanwhile', (
      tester,
    ) async {
      final device = await drawing(tester);

      await tester.tap(find.byIcon(Icons.arrow_back));
      unawaited(
        tester
            .state<NavigatorState>(find.byType(Navigator))
            .push(
              MaterialPageRoute<void>(builder: (_) => const Text('a file')),
            ),
      );
      await closes(tester);
      await tester.pump(const Duration(seconds: 1));

      expect(find.text('a file'), findsOneWidget);
      await end(tester, device);
    });
  });

  testWidgets('Save pressed twice asks once, and again after a cancel', (
    tester,
  ) async {
    final device = await open(tester);

    await tester.tap(find.byIcon(Icons.save_outlined));
    await tester.tap(find.byIcon(Icons.save_outlined), warnIfMissed: false);
    await shows(tester, find.text(l10nGlobal.paintProjectName));
    await tester.tap(find.text(l10nGlobal.commonCancel));
    await runTurns(tester);
    await tester.pump(const Duration(seconds: 1));

    expect(find.text(l10nGlobal.paintProjectName), findsNothing);
    await tester.tap(find.byIcon(Icons.save_outlined));
    await shows(tester, find.text(l10nGlobal.paintProjectName));
    await end(tester, device);
  });
}
