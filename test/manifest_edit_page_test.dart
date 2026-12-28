import 'dart:async';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:flipperlib/flipperlib.dart' hide DateTime, File;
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

import 'firmware_fixture.dart';

/// The manifest edited as text, with the real editor over the real page.
///
/// `manifest_apply_test.dart` covers what a text does to the pack. This is
/// what the user is told about it: the editor shows a notification of its own
/// when it saves, and only one is on screen at a time.
class _Offline implements FlipperClient {
  final _connection = StreamController<FlipperConnectionState>.broadcast();

  @override
  bool get isConnected => false;

  @override
  Stream<FlipperConnectionState> get connectionStream => _connection.stream;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

late DeviceController _device;

/// Pumps until [done]. The animations and the text are real files, and each
/// read or write of one needs real time and then a frame.
Future<void> _until(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(done(), isTrue);
}

bool _shown(Finder finder) => finder.evaluate().isNotEmpty;

CodeLineEditingController _text(WidgetTester tester) =>
    tester.widget<CodeEditor>(find.byType(CodeEditor)).controller!;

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
  final (device, _) = mountedDevice();
  _device = device;
  await tester.pumpWidget(
    wrapWithDevice(ProjectManagerPage(client: _Offline()), device),
  );
  await _until(tester, () => _shown(find.text('B')));
  await tester.tap(find.byIcon(Icons.select_all));
  await tester.pump();
  await _reopenManifest(tester);
}

Future<void> _reopenManifest(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.edit_note));
  await _until(tester, () => _shown(find.byType(CodeEditor)));
  await tester.pump(const Duration(seconds: 1));
}

/// Saves [text], and waits until that [says] what it should, and until the
/// editor had time to close.
Future<void> _save(
  WidgetTester tester,
  String text, {
  required String says,
}) async {
  _text(tester).text = text;
  await tester.pump();
  await tester.tap(find.byIcon(Icons.save));
  await _until(tester, () => _shown(find.text(says)));
  await tester.pump(const Duration(seconds: 1));
}

/// Lets the notification go and ends the case.
Future<void> _end(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 10));
  await closeDevice(tester, _device);
}

String _failed(String reason) =>
    l10nGlobal.fmFailedBecause(l10nGlobal.editorSaveFailed, reason);

const _good = 'Name: A\nWeight: 9\n\nName: B\nWeight: 9\n';

void main() {
  late io.Directory root;

  setUp(() {
    root = io.Directory.systemTemp.createTempSync('manifest_edit_page');
    debugUseDocumentsRoot(root);
  });

  tearDown(() {
    debugUseDocumentsRoot(null);
    root.deleteSync(recursive: true);
  });

  testWidgets('text that can all be used is applied, and that is said', (
    tester,
  ) async {
    await _openManifest(tester);
    expect(_text(tester).text, allOf(contains('Name: A'), contains('Name: B')));

    await _save(tester, _good, says: l10nGlobal.paintManifestApplied);

    expect(find.byType(TextEditorPage), findsNothing);
    await _reopenManifest(tester);
    expect('Weight: 9'.allMatches(_text(tester).text), hasLength(2));
    await _end(tester);
  });

  testWidgets('a part that could not be used is what is said at the end', (
    tester,
  ) async {
    await _openManifest(tester);

    await _save(
      tester,
      _good.replaceFirst('Name: B', 'Nme: B'),
      says: l10nGlobal.paintManifestNameless(1),
    );

    expect(find.byType(TextEditorPage), findsNothing);
    await _reopenManifest(tester);
    expect(_text(tester).text, contains('Name: A'));
    expect(_text(tester).text, isNot(contains('Name: B')));
    await _end(tester);
  });

  for (final (what, text, reason) in [
    (
      'names nothing',
      _good.replaceAll('Name:', 'Nme:'),
      l10nGlobal.paintManifestNameless(2),
    ),
    (
      'names no animation from here',
      _good.replaceAll('Name: ', 'Name: X'),
      l10nGlobal.paintManifestInvalid,
    ),
    ('is empty', '', l10nGlobal.paintManifestInvalid),
  ]) {
    testWidgets('text that $what is not saved, and stays to be put right', (
      tester,
    ) async {
      await _openManifest(tester);

      await _save(tester, text, says: _failed(reason));

      expect(find.byType(TextEditorPage), findsOneWidget);
      expect(_text(tester).text, text);

      // Put right, the same page saves it.
      await _save(tester, _good, says: l10nGlobal.paintManifestApplied);
      expect(find.byType(TextEditorPage), findsNothing);
      await _end(tester);
    });
  }

  testWidgets('text that could not be used and is left changes no pack', (
    tester,
  ) async {
    await _openManifest(tester);
    await _save(
      tester,
      'Name: X\nWeight: 9\n',
      says: _failed(l10nGlobal.paintManifestInvalid),
    );
    await tester.pageBack();
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text(l10nGlobal.keyDictsLeave));
    await _until(tester, () => !_shown(find.byType(TextEditorPage)));

    await _reopenManifest(tester);
    expect(_text(tester).text, allOf(contains('Name: A'), contains('Name: B')));
    expect(_text(tester).text, isNot(contains('Weight: 9')));
    await _end(tester);
  });
}
