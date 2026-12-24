import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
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
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'archive_fakes.dart';
import 'firmware_fixture.dart';
import 'picker_fakes.dart';

/// The seconds between a tap and its picker, on Windows.
///
/// The folder a picker opens in may be on the network, and [_limit] is how
/// long the app waits for one to answer (#489). It used to be frozen for that
/// time. Now it is not, and nothing on screen says a picker is coming - so a
/// user taps again, or leaves.
const _limit = Duration(seconds: 10);

/// A mapped drive. Nothing has one, and what answers for it is another isolate,
/// which the fake clock here does not wait for: until [_limit] is up the app is
/// waiting.
const _folder = r'Z:\gone';

/// The archive as `KeyActionsSheet` sees it: a Flipper that has every key.
class _Keys extends ChangeNotifier implements ArchiveController {
  @override
  bool get isConnected => true;

  @override
  String? get lastFailure => null;

  @override
  Future<List<int>?> readKeyBytes(ArchiveKey k) async => const [1];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ArchiveKey _key(String name) => ArchiveKey(
  name: name,
  category: ArchiveCategory.nfc,
  state: ArchiveKeyState.synced,
);

void main() {
  late DeviceController device;
  late FakeFlipperClient client;
  late StubFilePicker picker;

  setUp(() {
    (device, client) = mountedDevice();
    client.arriveQuietly();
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

  // Each surface that opens a picker: the page it is on, and the tap.
  final surfaces =
      <String, (Widget Function(), Future<void> Function(WidgetTester))>{
        'uploading files': (
          () => FileManagerPage(client: ListingFlipper()),
          (tester) =>
              tapIn(tester, find.byIcon(Icons.add), l10nGlobal.fmUploadFiles),
        ),
        'uploading a folder': (
          () => FileManagerPage(client: ListingFlipper()),
          (tester) =>
              tapIn(tester, find.byIcon(Icons.add), l10nGlobal.fmUploadFolder),
        ),
        'importing a picture': (
          // Phone-shaped: the wide layout's column does not fit the test font.
          () => const Center(child: SizedBox(width: 400, child: PaintPage())),
          (tester) => tapIn(
            tester,
            find.byIcon(Icons.adaptive.more),
            l10nGlobal.paintImport,
          ),
        ),
        'opening a capture to plot': (
          () => const PulsePlotterPage(),
          (tester) async {
            await tester.tap(find.byTooltip('Open signal file'));
            await tester.pump();
          },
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
        ),
        'saving a key': (
          () => Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  KeyActionsSheet.show(context, _Keys(), _key('door')),
              child: const Text('door'),
            ),
          ),
          (tester) => tapIn(tester, find.text('door'), l10nGlobal.fmDownload),
        ),
      };

  for (final MapEntry(key: name, value: (page, tap)) in surfaces.entries) {
    group(name, () {
      final windows = TargetPlatformVariant.only(TargetPlatform.windows);

      testWidgets('opens one picker for two taps', (tester) async {
        await tester.pumpWidget(wrapWithDevice(page(), device));
        await tester.pumpAndSettle();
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

      testWidgets('opens none over another page', (tester) async {
        await tester.pumpWidget(wrapWithDevice(page(), device));
        await tester.pumpAndSettle();
        await tap(tester);
        await tester.pumpWidget(
          wrapWithDevice(const Text('elsewhere'), device),
        );

        await tester.pump(_limit);
        await tester.pumpAndSettle();
        expect(find.text('elsewhere'), findsOneWidget);
        expect(picker.calls, 0);
        await closeDevice(tester, device);
      }, variant: windows);
    });
  }

  testWidgets('saving one key does not refuse another', (tester) async {
    await tester.pumpWidget(
      wrapWithDevice(
        Builder(
          builder: (context) => Column(
            children: [
              for (final name in ['door', 'gate'])
                TextButton(
                  onPressed: () =>
                      KeyActionsSheet.show(context, _Keys(), _key(name)),
                  child: Text(name),
                ),
            ],
          ),
        ),
        device,
      ),
    );
    await tapIn(tester, find.text('door'), l10nGlobal.fmDownload);
    await tapIn(tester, find.text('gate'), l10nGlobal.fmDownload);
    await tester.pump(_limit);
    await tester.pumpAndSettle();
    expect(picker.calls, 2);
    await closeDevice(tester, device);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
