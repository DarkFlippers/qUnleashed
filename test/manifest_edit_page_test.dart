import 'dart:io' as io;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/path.dart';
import 'package:qunleashed/pages/archive/editor/page.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/pages/tools/paint/dolphin_animation.dart';
import 'package:qunleashed/pages/tools/paint/manager/page.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/storage/paths.dart';
import 'package:re_editor/re_editor.dart';

import 'documents_root_fakes.dart' show useTempRoot;
import 'firmware_fixture.dart';
import 'pump_until.dart';

late DeviceController _device;

CodeLineEditingController _text(WidgetTester tester) =>
    tester.widget<CodeEditor>(find.byType(CodeEditor)).controller!;

final _editor = find.byType(TextEditorPage);

/// Opens the manifest of a library with the animations `A` and `B`, both in
/// the pack.
Future<void> _openManifest(WidgetTester tester) async {
  await tester.runAsync(() async {
    final projects = await appProjectsDirectory();
    for (final name in ['A', 'B']) {
      await writeDolphinFolder(
        io.Directory(pathJoin([projects.path, name])),
        frames: [Uint8List(dolphinFrameWidth * dolphinFrameHeight)],
        passiveFrames: 1,
        frameRate: 2,
        duration: 3600,
        activeCycles: 1,
        activeCooldown: 5,
      );
    }
  });
  final (device, client) = mountedDevice();
  _device = device;
  await tester.pumpWidget(
    wrapWithDevice(ProjectManagerPage(client: client), device),
  );
  await shows(tester, find.text('B'));
  await tester.tap(find.byIcon(Icons.select_all));
  await tester.pump();
  await _reopenManifest(tester);
}

Future<void> _reopenManifest(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.edit_note));
  await shows(tester, find.byType(CodeEditor));
}

/// Saves [text] and waits for the message [says], and for the editor to close
/// if it does.
Future<void> _save(
  WidgetTester tester,
  String text, {
  required String says,
}) async {
  _text(tester).text = text;
  await tester.pump();
  await tester.tap(find.byIcon(Icons.save));
  await shows(tester, find.text(says));
}

/// Goes back from the editor. With [asks] its text is not saved, and the
/// question about that is answered with Leave.
Future<void> _leave(WidgetTester tester, {bool asks = false}) async {
  await tester.pageBack();
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  if (asks) await tester.tap(find.text(l10nGlobal.keyDictsLeave));
  await runUntil(
    tester,
    () => _editor.evaluate().isEmpty,
    reason: 'the editor should close',
    frame: const Duration(milliseconds: 20),
  );
  // Time to delete the file it was given, and for a message that must not come.
  await runTurns(tester);
}

/// Lets the notification go and ends the case.
Future<void> _end(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 10));
  await closeDevice(tester, _device);
}

String _failed(String reason) =>
    l10nGlobal.fmFailedBecause(l10nGlobal.editorSaveFailed, reason);

const _good = 'Name: A\nWeight: 9\n\nName: B\nWeight: 9\n';

/// The manifest edited as text, with the real editor over the real page: when
/// the editor closes, and which message is left on screen. The editor shows one
/// of its own when it saves, and only one is up at a time.
///
/// What a text does to the pack is in `manifest_apply_test.dart`.
void main() {
  setUp(() => debugUseDocumentsRoot(useTempRoot()));
  tearDown(() => debugUseDocumentsRoot(null));

  testWidgets('text that can all be used is applied, and that is said', (
    tester,
  ) async {
    await _openManifest(tester);
    expect(_text(tester).text, allOf(contains('Name: A'), contains('Name: B')));

    await _save(tester, _good, says: l10nGlobal.paintManifestApplied);
    expect(_editor, findsNothing);

    await _reopenManifest(tester);
    expect('Weight: 9'.allMatches(_text(tester).text), hasLength(2));
    await _leave(tester);
    await _end(tester);
  });

  for (final (what, text, said) in [
    (
      'without a name',
      _good.replaceFirst('Name: B', 'Nme: B'),
      l10nGlobal.paintManifestNameless(1),
    ),
    (
      'with a name that is not there',
      _good.replaceFirst('Name: B', 'Name: Bx'),
      l10nGlobal.paintManifestUnknown(1),
    ),
    (
      'without a name, and one with a name that is not there,',
      '${_good.replaceFirst('Name: B', 'Nme: B')}\nName: C\nWeight: 9\n',
      '${l10nGlobal.paintManifestNameless(1)}\n'
          '${l10nGlobal.paintManifestUnknown(1)}',
    ),
  ]) {
    testWidgets('the message is about a block $what and the rest is applied', (
      tester,
    ) async {
      await _openManifest(tester);

      await _save(tester, text, says: said);
      expect(_editor, findsNothing);
      expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
      // Still up after the two seconds a notification usually has.
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text(said), findsOneWidget);

      await _reopenManifest(tester);
      expect(_text(tester).text, contains('Name: A'));
      expect(_text(tester).text, contains('Weight: 9'));
      expect(_text(tester).text, isNot(contains('Name: B')));
      await _leave(tester);
      await _end(tester);
    });
  }

  for (final (what, text, reason) in [
    (
      'names nothing',
      _good.replaceAll('Name:', 'Nme:'),
      l10nGlobal.paintManifestNameless(2),
    ),
    (
      'names only what is not there',
      _good.replaceAll('Name: ', 'Name: X'),
      l10nGlobal.paintManifestUnknown(2),
    ),
    ('is empty', '', l10nGlobal.paintManifestInvalid),
  ]) {
    testWidgets('text that $what is not saved, and stays to be put right', (
      tester,
    ) async {
      await _openManifest(tester);

      await _save(tester, text, says: _failed(reason));
      expect(_editor, findsOneWidget);
      expect(_text(tester).text, text);

      await _save(tester, _good, says: l10nGlobal.paintManifestApplied);
      expect(_editor, findsNothing);
      await _end(tester);
    });
  }

  testWidgets('left without a save that worked, the pack stays, and nothing '
      'is said', (tester) async {
    await _openManifest(tester);
    await _leave(tester);
    expect(find.text(l10nGlobal.paintManifestApplied), findsNothing);

    await _reopenManifest(tester);
    final reason = l10nGlobal.paintManifestUnknown(1);
    await _save(tester, 'Name: X\nWeight: 9\n', says: _failed(reason));
    await _leave(tester, asks: true);
    expect(find.text(reason), findsNothing);

    await _reopenManifest(tester);
    expect(_text(tester).text, allOf(contains('Name: A'), contains('Name: B')));
    expect(_text(tester).text, isNot(contains('Weight: 9')));
    await _leave(tester);
    await _end(tester);
  });
}
