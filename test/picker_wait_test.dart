import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/archive/category.dart';
import 'package:qunleashed/components/archive/models/key.dart';
import 'package:qunleashed/components/progress_button.dart';
import 'package:qunleashed/pages/archive/browser/page.dart';
import 'package:qunleashed/pages/archive/overview/controller.dart';
import 'package:qunleashed/pages/archive/overview/widgets/key_actions_sheet.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/pages/devices/firmware/directory.dart';
import 'package:qunleashed/pages/devices/firmware/update_state.dart';
import 'package:qunleashed/pages/devices/widgets/firmware_update_button.dart';
import 'package:qunleashed/pages/tools/paint/editor/page.dart';
import 'package:qunleashed/pages/tools/plotter/page.dart';
import 'package:qunleashed/pages/tools/remote/save_text.dart';
import 'package:qunleashed/services/connection/link_service.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'archive_fakes.dart';
import 'documents_root_fakes.dart';
import 'firmware_fixture.dart';
import 'kept_lines.dart';
import 'picker_fakes.dart';
import 'view_size.dart';

/// The seconds between a tap and its picker, on Windows.
///
/// The folder a picker opens in may be on the network, and [_limit] is how
/// long the app waits for a mapped drive to answer (#489). It used to be frozen
/// for as long as Windows took. Now it is not, and nothing on screen says a
/// picker is coming - so a user taps again, or leaves.
const _limit = Duration(seconds: 10);

/// A mapped drive. Nothing has one, and what answers for it is another isolate,
/// which the fake clock here does not wait for: until [_limit] is up the app is
/// waiting.
const _folder = r'Z:\gone';

/// The archive over a Flipper that has every key.
class _Keys extends ArchiveController {
  _Keys() : super(client: ListingFlipper());

  /// How many reads throw before one works.
  static int failures = 0;

  @override
  Future<List<int>?> readKeyBytes(ArchiveKey k) async =>
      failures-- > 0 ? throw StateError('the disk is full') : const [1];
}

/// Opens the sheet of a key called [name].
Widget _keyButton(String name) => Builder(
  builder: (context) => TextButton(
    onPressed: () => KeyActionsSheet.show(
      context,
      _Keys(),
      ArchiveKey(
        name: name,
        category: ArchiveCategory.nfc,
        state: ArchiveKeyState.synced,
      ),
    ),
    child: Text(name),
  ),
);

void main() {
  final windows = TargetPlatformVariant.only(TargetPlatform.windows);
  late DeviceController device;
  late FakeFlipperClient client;
  late StubFilePicker picker;

  setUp(() {
    (device, client) = mountedDevice();
    client.arriveQuietly();
    _Keys.failures = 0;
    // Or the firmware pick asks for this computer's own Downloads, which may be
    // on a drive that has to be waited for as well.
    useStubPathProvider(StubPathProvider());
    picker = StubFilePicker();
    FilePickerPlatform.instance = picker;
    SharedPreferences.setMockInitialValues({
      for (final place in ['disk', 'firmware', 'paint'])
        'picker_last_$place': _folder,
    });
  });

  Future<void> tapIn(WidgetTester tester, Finder menu, String entry) async {
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text(entry));
    await tester.pumpAndSettle();
  }

  // The surfaces that open a picker of their own, and one of those that share
  // `pickFolder`: the page it is on, and the tap. The device logs and the CLI
  // save through `saveTextToPickedFile` and are not here.
  final surfaces =
      <
        String,
        (Widget Function(), Future<void> Function(WidgetTester), String)
      >{
        'uploading files': (
          () => FileManagerPage(client: ListingFlipper()),
          (tester) =>
              tapIn(tester, find.byIcon(Icons.add), l10nGlobal.fmUploadFiles),
          'disk',
        ),
        'uploading a folder': (
          () => FileManagerPage(client: ListingFlipper()),
          (tester) =>
              tapIn(tester, find.byIcon(Icons.add), l10nGlobal.fmUploadFolder),
          'disk',
        ),
        'importing a picture': (
          () => const PaintPage(),
          (tester) => tapIn(
            tester,
            find.descendant(
              of: find.byType(AppBar),
              matching: find.byType(PopupMenuButton<int>),
            ),
            l10nGlobal.paintImport,
          ),
          'paint',
        ),
        'opening a capture to plot': (
          () => const PulsePlotterPage(),
          (tester) async {
            await tester.tap(find.byTooltip('Open signal file'));
            await tester.pump();
          },
          'disk',
        ),
        'choosing a firmware archive': (
          () => FirmwareUpdateButton(
            entry: unleashed,
            fetchState: FirmwareFetchState.ready,
            latestVersion: '1.0.0',
            deviceVersion: '0.9.0',
            deviceInfo: const {},
            selectedChannelId: kCustomFirmwareChannelId,
            selectedVariant: UnleashedVariant.extraPacks,
            client: client,
            links: LinkService.instance,
            install: ({
              required source,
              required client,
              required onState,
            }) async => const UpdateDone(),
          ),
          (tester) async {
            await tester.tap(find.byType(ProgressButton));
            await tester.pump();
          },
          'firmware',
        ),
        'saving a key': (
          () => _keyButton('door'),
          (tester) => tapIn(tester, find.text('door'), l10nGlobal.fmDownload),
          'disk',
        ),
      };

  Future<void> pumpPage(WidgetTester tester, Widget page) async {
    // Tall enough for the pixel editor, whose tools do not fit 600.
    sizeView(tester, const Size(1400, 2400));
    await tester.pumpWidget(wrapWithDevice(page, device));
    await tester.pumpAndSettle();
  }

  for (final MapEntry(key: name, value: (page, tap, place))
      in surfaces.entries) {
    group(name, () {
      testWidgets('opens one picker for two taps', (tester) async {
        await pumpPage(tester, page());
        await tap(tester);
        await tap(tester);
        expect(picker.calls, 0, reason: 'premise: still waiting');

        await tester.pump(_limit);
        await tester.pumpAndSettle();
        expect(picker.calls, 1);

        // And it is let go: the button is not dead from then on.
        await tap(tester);
        await tester.pump(_limit);
        await tester.pumpAndSettle();
        expect(picker.calls, 2);
        await closeDevice(tester, device);
      }, variant: windows);

      testWidgets('opens none once its page is gone', (tester) async {
        await pumpPage(tester, page());
        await tap(tester);
        await pumpPage(tester, const Text('elsewhere'));

        await tester.pump(_limit);
        await tester.pumpAndSettle();
        expect(find.text('elsewhere'), findsOneWidget);
        expect(picker.calls, 0);
        await closeDevice(tester, device);
      }, variant: windows);

      testWidgets('and one for the page that comes next', (tester) async {
        await pumpPage(tester, page());
        await tap(tester);
        await pumpPage(tester, const Text('elsewhere'));
        await pumpPage(tester, page());
        await tap(tester);

        await tester.pump(_limit);
        await tester.pumpAndSettle();
        expect(picker.calls, 1);
        await closeDevice(tester, device);
      }, variant: windows);

      testWidgets('opens another after one that failed', (tester) async {
        picker = StubFilePicker(failure: PlatformException(code: 'refused'));
        FilePickerPlatform.instance = picker;
        await pumpPage(tester, page());
        for (final calls in [1, 2]) {
          await tap(tester);
          await tester.pump(_limit);
          await tester.pumpAndSettle();
          expect(picker.calls, calls);
          await drainToast(tester);
          await tester.pumpAndSettle();
        }
        await closeDevice(tester, device);
      }, variant: windows);

      testWidgets('opens it in the folder of its own place', (tester) async {
        final root = useTempRoot();
        final folders = {
          for (final place in ['disk', 'firmware', 'paint'])
            place: usableUnder(root, place).path,
        };
        SharedPreferences.setMockInitialValues({
          for (final MapEntry(:key, :value) in folders.entries)
            'picker_last_$key': value,
        });
        await pumpPage(tester, page());
        await tap(tester);
        await tester.pumpAndSettle();

        expect(picker.initial, folders[place]);
        await closeDevice(tester, device);
      }, variant: windows);
    });
  }

  // A picker swiped away while it was still appearing answers nobody, and the
  // plugin ends that pick only when the next one is asked for.
  for (final name in [
    'uploading files',
    'importing a picture',
    'saving a key',
  ]) {
    testWidgets('$name on iOS asks again after one that never answered', (
      tester,
    ) async {
      final (page, tap, _) = surfaces[name]!;
      picker = StubFilePicker(gate: Completer<void>());
      FilePickerPlatform.instance = picker;
      await pumpPage(tester, page());
      await tap(tester);
      expect(picker.calls, 1, reason: 'premise: nothing to wait for here');

      await tap(tester);
      expect(picker.calls, 2);
      await closeDevice(tester, device);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  }

  // What the picker of the logs and of the CLI goes through. Both pages disable
  // their Save meanwhile.
  testWidgets('saving a text opens none once its page is gone', (tester) async {
    await pumpPage(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => saveTextToPickedFile(
            context,
            text: 'text',
            fileName: 'log.txt',
            dialogTitle: '',
            savedMessage: '',
            failedMessage: '',
            logTag: '[Test]',
          ),
          child: const Text('save'),
        ),
      ),
    );
    await tester.tap(find.text('save'));
    await tester.pump();
    await pumpPage(tester, const Text('elsewhere'));
    await tester.pump(_limit);
    await tester.pumpAndSettle();
    expect(picker.calls, 0);
    await closeDevice(tester, device);
  }, variant: windows);

  // The button is replaced whenever a version it shows changes, so the page can
  // still be there, with a button that looks as if nothing was tapped.
  testWidgets('a firmware pick given up on is in the log', (tester) async {
    final (page, tap, _) = surfaces['choosing a firmware archive']!;
    recordKeptLines();
    await pumpPage(tester, page());
    await tap(tester);
    await pumpPage(tester, const Text('elsewhere'));
    await tester.pump(_limit);
    await tester.pumpAndSettle();
    expect(keptAbout('before the archive picker opened'), hasLength(1));
    await closeDevice(tester, device);
  }, variant: windows);

  testWidgets('a key whose save threw can be saved again', (tester) async {
    _Keys.failures = 1;
    await pumpPage(tester, _keyButton('door'));
    final thrown = <Object>[];
    await runZonedGuarded(
      () => tapIn(tester, find.text('door'), l10nGlobal.fmDownload),
      (e, _) => thrown.add(e),
    );
    expect(thrown, hasLength(1), reason: 'premise');

    await tapIn(tester, find.text('door'), l10nGlobal.fmDownload);
    await tester.pump(_limit);
    await tester.pumpAndSettle();
    expect(picker.calls, 1);
    await closeDevice(tester, device);
  }, variant: windows);

  testWidgets('saving one key does not refuse another', (tester) async {
    await tester.pumpWidget(
      wrapWithDevice(
        Column(children: [_keyButton('door'), _keyButton('gate')]),
        device,
      ),
    );
    await tapIn(tester, find.text('door'), l10nGlobal.fmDownload);
    await tapIn(tester, find.text('gate'), l10nGlobal.fmDownload);
    await tester.pump(_limit);
    await tester.pumpAndSettle();
    expect(picker.calls, 2);
    await closeDevice(tester, device);
  }, variant: windows);
}
