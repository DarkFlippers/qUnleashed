import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/archive/category.dart';
import 'package:qunleashed/components/archive/models/key.dart';
import 'package:qunleashed/components/navigation.dart';
import 'package:qunleashed/pages/archive/overview/controller.dart';
import 'package:qunleashed/pages/archive/overview/widgets/key_actions_sheet.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/logging.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'archive_fakes.dart';
import 'firmware_fixture.dart';
import 'kept_lines.dart';
import 'picker_fakes.dart';

const _localPath = 'local-copy/door.sub';
const _remotePath = '/ext/subghz/door.sub';

/// Windows' message for error 5. The real one is in the system's language.
const _refused = 'Access is denied';

/// A key's local copy. Without `bytes` the system refuses to open it:
/// `exists()` says yes, and the read throws (QUNLEASHED-5B). With `gone`,
/// `exists()` says no.
class _LocalCopy implements io.File {
  _LocalCopy({this._bytes, this._gone = false});

  final Uint8List? _bytes;
  final bool _gone;

  @override
  Future<bool> exists() async => !_gone;

  @override
  Future<Uint8List> readAsBytes() async =>
      _bytes ??
      (throw const io.PathAccessException(
        _localPath,
        io.OSError(_refused, 5),
        'Cannot open file',
      ));

  // Not a FileSystemException, which the code under test takes for a refusal.
  // The sheet does get here: it reads the copy as text for its coordinates
  // before it opens, and takes any error for "none".
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} is not faked');
}

base class _Disk extends io.IOOverrides {
  _Disk(this.copy);

  final _LocalCopy copy;

  @override
  io.File createFile(String path) =>
      path == _localPath ? copy : super.createFile(path);
}

void main() {
  late DeviceController device;
  late FakeFlipperClient flipper;
  late ArchiveController archive;
  late StubFilePicker picker;
  late List<PlotterArgs> plotted;

  setUp(() {
    recordKeptLines();
    (device, flipper) = mountedDevice();
    flipper
      ..arriveQuietly()
      ..bodies[_remotePath] = 'from the Flipper';
    archive = ArchiveController(client: flipper);
    addTearDown(archive.dispose);
    FilePickerPlatform.instance = picker = StubFilePicker();
    SharedPreferences.setMockInitialValues({});
    plotted = [];
    registerRoute(AppRoute.plotter, (_, args) {
      plotted.add(args! as PlotterArgs);
      return const Text('plotter');
    });
  });

  void localCopy(_LocalCopy copy) {
    io.IOOverrides.global = _Disk(copy);
    addTearDown(() => io.IOOverrides.global = null);
  }

  ArchiveKey key(ArchiveKeyState state) => ArchiveKey(
    name: 'door',
    category: ArchiveCategory.subghz,
    state: state,
    localPath: _localPath,
  );

  /// Leaves an earlier action's failure behind, which is no reason for what
  /// comes next, and takes the Flipper away.
  Future<void> failOnceAndDisconnect() async {
    flipper.readFailures.add(_remotePath);
    await archive.readKeyBytes(key(ArchiveKeyState.synced));
    expect(archive.lastFailure, isNotNull, reason: 'premise');
    flipper.depart();
  }

  Future<void> choose(
    WidgetTester tester,
    String action, {
    ArchiveKeyState state = ArchiveKeyState.synced,
  }) async {
    await tester.pumpWidget(
      wrapWithDevice(
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  KeyActionsSheet.show(context, archive, key(state)),
              child: const Text('door'),
            ),
          ),
        ),
        device,
      ),
    );
    await tester.tap(find.text('door'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(action));
    await settle(tester);
  }

  // The two actions that read the local copy and fall back to the Flipper's:
  // the label, the bytes it went on with, and its message for a key it could
  // not read.
  final actions = <String, (String, String? Function(), String)>{
    'Download': (
      l10nGlobal.fmDownload,
      () => switch (picker.savedBytes) {
        final bytes? => String.fromCharCodes(bytes),
        null => null,
      },
      l10nGlobal.fmDownloadFailed,
    ),
    'Plotter': (
      l10nGlobal.archivePlotter,
      () => plotted.isEmpty ? null : String.fromCharCodes(plotted.single.bytes),
      l10nGlobal.archiveCouldNotRead('door.sub'),
    ),
  };

  // The picker writes the copy itself. A full disk used to be shown as "Saving
  // is not supported on this platform". #224
  testWidgets('Download says why when the copy cannot be written', (
    tester,
  ) async {
    FilePickerPlatform.instance = StubFilePicker(
      failure: const io.FileSystemException(
        'writeFrom failed',
        '',
        io.OSError('No space left on device', 28),
      ),
    );
    localCopy(_LocalCopy(bytes: ascii.encode('from the disk')));
    await choose(tester, l10nGlobal.fmDownload);

    expect(find.textContaining('No space left on device'), findsOneWidget);
    expect(keptAbout('[Archive] save failed'), hasLength(1));
    await drainToast(tester);
    await closeDevice(tester, device);
  });

  for (final MapEntry(key: name, value: (label, given, failed))
      in actions.entries) {
    group('$name, with a local copy that', () {
      testWidgets('opens, does not ask the Flipper', (tester) async {
        localCopy(_LocalCopy(bytes: ascii.encode('from the disk')));
        await choose(tester, label);

        expect(given(), 'from the disk');
        expect(flipper.requests, isEmpty);
        await closeDevice(tester, device);
      });

      testWidgets('is refused, reads the key from the Flipper', (tester) async {
        localCopy(_LocalCopy());
        await choose(tester, label);

        expect(given(), 'from the Flipper');
        // Nothing on screen says that the local copy was refused, so the log
        // is the only record.
        final line = keptAbout('local $_remotePath unreadable').single;
        expect(line, contains('errno = 5'));
        expect(keptLevelOf(line), KeptLevel.warning);
        await closeDevice(tester, device);
      });

      testWidgets('is refused, says why with no Flipper', (tester) async {
        localCopy(_LocalCopy());
        await failOnceAndDisconnect();
        await choose(tester, label);

        expect(find.text('$failed: $_refused'), findsOneWidget);
        expect(given(), isNull);
        await drainToast(tester);
        await closeDevice(tester, device);
      });

      testWidgets('is refused, says why when the Flipper has no such key', (
        tester,
      ) async {
        localCopy(_LocalCopy());
        await choose(tester, label, state: ArchiveKeyState.local);

        expect(find.text('$failed: $_refused'), findsOneWidget);
        expect(given(), isNull);
        await drainToast(tester);
        await closeDevice(tester, device);
      });

      testWidgets('is refused, says why the Flipper did not give it either', (
        tester,
      ) async {
        localCopy(_LocalCopy());
        flipper.readFailures.add(_remotePath);
        await choose(tester, label);

        expect(
          find.textContaining(RegExp('^$failed: .*ERROR_STORAGE_DENIED')),
          findsOneWidget,
        );
        expect(given(), isNull);
        await drainToast(tester);
        await closeDevice(tester, device);
      });

      testWidgets('is gone, reads the key from the Flipper', (tester) async {
        localCopy(_LocalCopy(gone: true));
        await choose(tester, label);

        expect(given(), 'from the Flipper');
        expect(keptAbout('unreadable'), isEmpty);
        await closeDevice(tester, device);
      });

      testWidgets('is gone, gives no reason with no Flipper', (tester) async {
        localCopy(_LocalCopy(gone: true));
        await failOnceAndDisconnect();
        await choose(tester, label);

        expect(find.text(failed), findsOneWidget);
        expect(keptAbout('unreadable'), isEmpty);
        expect(given(), isNull);
        await drainToast(tester);
        await closeDevice(tester, device);
      });
    });
  }
}
