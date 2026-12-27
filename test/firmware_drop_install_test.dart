// A firmware archive dropped onto the firmware card - or picked with the
// card's own update button - puts the card into own-file mode: the update
// button installs *that* file. A drop also gives the card the custom
// channel's reaction - the very `setChannel` the channel dropdown runs for a
// hand-picked Custom: the channel says Custom, the variant row goes away
// with it, and the file row - always on the card, under the channel row -
// names the file instead of asking for one: the dropdown's own rectangle,
// the file's name in it, tappable to re-pick at the file's folder. A pick
// does not move the channel: the picker opens from the custom channel, or
// from a link that keeps the selection across launches.
//
// Both halves are here for both routes: the file changing what the button
// offers, and the press that follows installing it - the drop's one press,
// and the picker's second.

import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flipperlib/flipperlib.dart' hide DateTime, File;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/path.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/pages/devices/firmware/directory.dart';
import 'package:qunleashed/pages/devices/firmware/source.dart';
import 'package:qunleashed/pages/devices/firmware/update_state.dart';
import 'package:qunleashed/pages/devices/firmware/update_tracker.dart';
import 'package:qunleashed/pages/devices/widgets/firmware_card.dart';
import 'package:qunleashed/pages/devices/widgets/firmware_update_button.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:super_clipboard/super_clipboard.dart';
import 'package:super_drag_and_drop/super_drag_and_drop.dart';

import 'firmware_fixture.dart';
import 'picker_fakes.dart';

/// The install seam's shape, as `FirmwareUpdateButton` and `FirmwareCard`
/// both declare it.
typedef _Install = Future<UpdateState> Function({
  required FirmwareSource source,
  required FlipperClient client,
  required void Function(UpdateState) onState,
});

// The drop harness, as `file_drop_region_test.dart` has it: a dropped item
// whose read answers a file URI, and the session the region is handed.

class _Reader implements DataReader {
  _Reader.uri(this._uri);

  final Uri? _uri;

  @override
  bool canProvide(DataFormat format) => format == Formats.fileUri;

  @override
  ReadProgress? getValue<T extends Object>(
    ValueFormat<T> format,
    AsyncValueChanged<T?> onValue, {
    ValueChanged<Object>? onError,
  }) {
    scheduleMicrotask(() => onValue(_uri as T?));
    return _Progress();
  }

  @override
  ReadProgress? getFile(
    FileFormat? format,
    AsyncValueChanged<DataReaderFile> onFile, {
    ValueChanged<Object>? onError,
    bool allowVirtualFiles = true,
    bool synthesizeFilesFromURIs = true,
  }) {
    scheduleMicrotask(() => onError?.call(StateError('no content')));
    return _Progress();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Progress implements ReadProgress {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Item extends DropItem {
  _Item(this.dataReader);

  @override
  final DataReader dataReader;

  @override
  Object? get localData => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session extends DropSession {
  _Session(this.items);

  @override
  final List<DropItem> items;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late DeviceController device;
  late FakeFlipperClient client;

  setUp(() {
    resetFirmwareState();
    (device, client) = mountedDevice();
    client.arriveQuietly();
    addTearDown(() {
      // FirmwareUpdateTracker is a process-wide singleton, so a state left by
      // one case disables the button in the next.
      FirmwareUpdateTracker.instance.clear(client.scopedDeviceId);
    });
  });

  /// The archive the tests drop, and the path the card will carry.
  final dropped = Uri.file('/tmp/my-firmware.tgz', windows: false);
  final droppedPath = dropped.toFilePath();

  /// Drops [dropped] - or [uri], for the scenes that drop something else -
  /// on the card, the way `file_drop_region_test.dart` does: the region's
  /// own handler, with a session the platform would have built.
  ///
  /// Two pumps, where the region's own test needs one: the read answers from
  /// a microtask, so the first pump is what lets `onFiles` run and set the
  /// card's state, and the second is the frame that rebuilds the button
  /// around it.
  Future<void> drop(WidgetTester tester, {Uri? uri}) async {
    final region = tester.widget<DropRegion>(find.byType(DropRegion));
    await region.onPerformDrop(
      PerformDropEvent(
        session: _Session([_Item(_Reader.uri(uri ?? dropped))]),
        position: DropPosition(local: Offset.zero, global: Offset.zero),
        acceptedOperation: DropOperation.copy,
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  /// The button as it stands, to read the selection and the card's local file
  /// off it - the two things a drop or a pick must not move and must set.
  FirmwareUpdateButton button(WidgetTester tester) =>
      tester.widget<FirmwareUpdateButton>(find.byType(FirmwareUpdateButton));

  Future<void> pumpCard(
    WidgetTester tester, {
    String? deviceVersion,
    required _Install install,
  }) async {
    await tester.pumpWidget(
      wrapWithDevice(
        FirmwareCard(
          deviceVersion: deviceVersion,
          deviceInfo: const {},
          install: install,
        ),
        device,
      ),
    );
    await tester.pumpAndSettle();
  }

  /// A feed with both channels the selection tests need, each carrying the
  /// one build `deviceVersion: '1.0.0'` installs.
  void feedBothChannels() => feedEvery(
    (_) async => feed([
      channelJson('release', [versionJson('1.0.0')], title: 'Release'),
      channelJson('development', [versionJson('1.0.0')], title: 'Development'),
    ]),
  );

  testWidgets('a drop onto a card gives it the custom channel\'s reaction: '
      'the channel says Custom, the variant row goes, and the button '
      'installs the file', (tester) async {
    // The scene the drop has to work in: a real channel is selected, and its
    // build is the one installed, so the button says NO UPDATE - and with a
    // real channel on an unlshd entry, the variant row is on the card.
    feedBothChannels();
    await alreadyChose(channel: 'development');
    final picker = StubFilePicker();
    FilePickerPlatform.instance = picker;

    final sources = <FirmwareSource>[];
    await pumpCard(
      tester,
      deviceVersion: '1.0.0',
      install: ({required source, required client, required onState}) async {
        sources.add(source);
        onState(const UpdateDone());
        return const UpdateDone();
      },
    );

    // Premise: the development channel is the selection, its build is
    // installed, and the variant row is on the card.
    expect(button(tester).selectedChannelId, 'development');
    expect(find.text(l10n.fwuLabelNoUpdate.toUpperCase()), findsOneWidget);
    expect(find.text(l10n.firmwareBuildVariant), findsOneWidget);

    await drop(tester);

    // The drop ran the very code the channel dropdown runs for a hand-picked
    // Custom: the selection moved to the custom channel, the dropdown says
    // so, and the variant row went away with it - a file is not a channel's
    // build, and `_supportsVariantSelection` has nothing to offer for one.
    expect(button(tester).selectedChannelId, kCustomFirmwareChannelId);
    expect(find.text(l10n.firmwareChannelCustom), findsWidgets);
    expect(find.text(l10n.firmwareBuildVariant), findsNothing);

    // The file row was on the card before the drop too, asking for a file;
    // now it names the one it holds - the file's name, in the dropdown's own
    // rectangle - and the variant row is gone with it.
    expect(find.text(l10n.firmwareFileRow), findsOneWidget);
    expect(find.text('my-firmware.tgz'), findsOneWidget);
    expect(find.text(l10n.firmwareFileRowNone), findsNothing);

    // And the button offers to install the dropped file, by its name and not
    // its path, with the picker staying shut: the file is already in hand.
    expect(find.text(l10n.fwuLabelInstall), findsOneWidget);
    expect(find.text(l10n.fwuDescLocalFile('my-firmware.tgz')), findsOneWidget);
    expect(picker.calls, 0, reason: 'nothing has been pressed yet');

    await closeDevice(tester, device);
  });

  testWidgets('the file row is on the card before any file, and its chip '
      'opens the picker', (tester) async {
    feedBothChannels();
    await alreadyChose(channel: 'development');
    final picker = StubFilePicker(
      files: [StubPickedFile(path: '/tmp/picked.tgz', name: 'picked.tgz')],
    );
    FilePickerPlatform.instance = picker;

    final sources = <FirmwareSource>[];
    await pumpCard(
      tester,
      deviceVersion: '1.0.0',
      install: ({required source, required client, required onState}) async {
        sources.add(source);
        onState(const UpdateDone());
        return const UpdateDone();
      },
    );

    // The row is under the channel row before anything is dropped or
    // picked: the card's controls say "which archive" from the first
    // frame, and the chip says "choose one first" until there is one.
    expect(find.text(l10n.firmwareFileRow), findsOneWidget);
    expect(find.text(l10n.firmwareFileRowNone), findsOneWidget);
    expect(picker.calls, 0, reason: 'nothing has been pressed yet');

    await tester.tap(find.text(l10n.firmwareFileRowNone));
    await tester.pumpAndSettle();
    expect(picker.calls, 1);

    // The pick fills the state a drop does: the row names the file instead
    // of asking for one, and the button offers to install it.
    expect(find.text('picked.tgz'), findsOneWidget);
    expect(find.text(l10n.firmwareFileRowNone), findsNothing);
    expect(find.text(l10n.fwuLabelInstall), findsOneWidget);

    await closeDevice(tester, device);
  });

  testWidgets('a drop that carries no .tgz is refused out loud', (
    tester,
  ) async {
    feedBothChannels();
    await alreadyChose(channel: 'development');
    final picker = StubFilePicker();
    FilePickerPlatform.instance = picker;

    final sources = <FirmwareSource>[];
    await pumpCard(
      tester,
      deviceVersion: '1.0.0',
      install: ({required source, required client, required onState}) async {
        sources.add(source);
        onState(const UpdateDone());
        return const UpdateDone();
      },
    );

    await drop(tester, uri: Uri.file('/tmp/my-firmware.zip', windows: false));
    await tester.pumpAndSettle();

    // The refusal is said, not swallowed: the card flashes .tgz and nothing
    // else, and the file is in the user's hand.
    expect(find.text(l10n.fwuOnlyTgz), findsOneWidget);

    // And nothing moved: the channel is still the server's, the card holds
    // no file - the file row still asks for one - and the button still
    // offers the channel's own build.
    expect(button(tester).selectedChannelId, 'development');
    expect(button(tester).localFile, isNull);
    expect(find.text(l10n.firmwareFileRowNone), findsOneWidget);
    expect(find.text(l10n.fwuLabelNoUpdate.toUpperCase()), findsOneWidget);
    expect(picker.calls, 0);

    await closeDevice(tester, device);
  });

  testWidgets('the file row\'s chip re-picks at the file\'s own folder', (
    tester,
  ) async {
    feedBothChannels();
    await alreadyChose(channel: 'development');
    final picker = StubFilePicker(
      files: [StubPickedFile(path: '/tmp/other.tgz', name: 'other.tgz')],
    );
    FilePickerPlatform.instance = picker;

    final sources = <FirmwareSource>[];
    await pumpCard(
      tester,
      deviceVersion: '1.0.0',
      install: ({required source, required client, required onState}) async {
        sources.add(source);
        onState(const UpdateDone());
        return const UpdateDone();
      },
    );
    await drop(tester);

    // The row is on the card: the title, and the file's name in the
    // dropdown's own rectangle.
    expect(find.text(l10n.firmwareFileRow), findsOneWidget);
    expect(find.text('my-firmware.tgz'), findsOneWidget);

    // The tap opens the same archive picker the button's custom channel
    // opens - at the folder holding the file already on the card, so the
    // user replacing a file is not sent somewhere else to navigate back.
    await tester.tap(find.text('my-firmware.tgz'));
    await tester.pumpAndSettle();
    expect(picker.calls, 1);
    expect(picker.initial, dirname(droppedPath));

    // The re-pick fills the state a drop does: the button offers the new
    // file, and the row says its name instead of the old one's.
    expect(find.text(l10n.fwuDescLocalFile('other.tgz')), findsOneWidget);
    expect(find.text('my-firmware.tgz'), findsNothing);
    expect(find.text('other.tgz'), findsOneWidget);

    await closeDevice(tester, device);
  });

  testWidgets('the press that follows installs the dropped file, and never '
      'opens the archive picker', (tester) async {
    feedBothChannels();
    await alreadyChose(channel: 'development');
    final picker = StubFilePicker();
    FilePickerPlatform.instance = picker;

    final sources = <FirmwareSource>[];
    await pumpCard(
      tester,
      deviceVersion: '1.0.0',
      install: ({required source, required client, required onState}) async {
        sources.add(source);
        onState(const UpdateDone());
        return const UpdateDone();
      },
    );
    await drop(tester);

    await tester.tap(find.text(l10n.fwuLabelInstall));
    await tester.pumpAndSettle();

    expect(sources, hasLength(1));
    final source = sources.single;
    expect(source, isA<LocalFirmwareSource>());
    expect((source as LocalFirmwareSource).path, droppedPath);
    // The picker stayed shut: the archive was dropped, not picked.
    expect(picker.calls, 0);

    await closeDevice(tester, device);
  });

  testWidgets('a drop overrides the custom channel too', (tester) async {
    // The custom channel's press opens the picker - the one path a dropped
    // file must not send the user down.
    await alreadyChose(channel: kCustomFirmwareChannelId);
    final picker = StubFilePicker();
    FilePickerPlatform.instance = picker;

    final sources = <FirmwareSource>[];
    await pumpCard(
      tester,
      deviceVersion: '1.0.0',
      install: ({required source, required client, required onState}) async {
        sources.add(source);
        onState(const UpdateDone());
        return const UpdateDone();
      },
    );

    // Premise: the custom channel offers a pick, and says so.
    expect(find.text(l10n.fwuDescPickInstall), findsOneWidget);

    await drop(tester);

    expect(find.text(l10n.fwuDescLocalFile('my-firmware.tgz')), findsOneWidget);
    expect(find.text(l10n.fwuDescPickInstall), findsNothing);

    await tester.tap(find.text(l10n.fwuLabelInstall));
    await tester.pumpAndSettle();

    expect(sources, hasLength(1));
    final source = sources.single;
    expect(source, isA<LocalFirmwareSource>());
    expect((source as LocalFirmwareSource).path, droppedPath);
    expect(picker.calls, 0);

    await closeDevice(tester, device);
  });

  testWidgets('picking with the button\'s own picker fills the card\'s state, '
      'and the press after installs it', (tester) async {
    // The custom channel is the one path whose press opens the picker, so it
    // is the scene the two-press route runs in: the first press picks, the
    // pick answers up to the card, and the press after installs.
    await alreadyChose(channel: kCustomFirmwareChannelId);
    final picker = StubFilePicker(
      files: [StubPickedFile(path: droppedPath, name: 'my-firmware.tgz')],
    );
    FilePickerPlatform.instance = picker;

    final sources = <FirmwareSource>[];
    await pumpCard(
      tester,
      deviceVersion: '1.0.0',
      install: ({required source, required client, required onState}) async {
        sources.add(source);
        onState(const UpdateDone());
        return const UpdateDone();
      },
    );

    // Premise: the custom channel offers a pick, and says so.
    expect(find.text(l10n.fwuDescPickInstall), findsOneWidget);

    // Press one opens the picker. Nothing is installed by it.
    await tester.tap(find.text(l10n.fwuLabelInstall));
    await tester.pumpAndSettle();
    expect(picker.calls, 1);
    expect(
      sources,
      isEmpty,
      reason: 'the pick answers, and the press after installs',
    );

    // The pick answered up to the card, filling the same state a drop does:
    // the button now offers to install the picked file, by its name and not
    // its path.
    expect(find.text(l10n.fwuLabelInstall), findsOneWidget);
    expect(find.text(l10n.fwuDescLocalFile('my-firmware.tgz')), findsOneWidget);

    // Press two installs what the pick chose.
    await tester.tap(find.text(l10n.fwuLabelInstall));
    await tester.pumpAndSettle();

    expect(sources, hasLength(1));
    final source = sources.single;
    expect(source, isA<LocalFirmwareSource>());
    expect((source as LocalFirmwareSource).path, droppedPath);

    await closeDevice(tester, device);
  });

  testWidgets('moving the carousel takes the card\'s file with it', (
    tester,
  ) async {
    // A file dropped or picked for one firmware is not an answer for the
    // next, and the button is keyed on the firmware: the card clears the file
    // when the carousel moves, and the next firmware's button starts from its
    // channel.
    feedBothChannels();
    await alreadyChose(channel: 'development');
    final picker = StubFilePicker();
    FilePickerPlatform.instance = picker;

    final sources = <FirmwareSource>[];
    await pumpCard(
      tester,
      deviceVersion: '1.0.0',
      install: ({required source, required client, required onState}) async {
        sources.add(source);
        onState(const UpdateDone());
        return const UpdateDone();
      },
    );
    await drop(tester);
    expect(find.text(l10n.fwuDescLocalFile('my-firmware.tgz')), findsOneWidget);

    await tester.tap(find.byIcon(Icons.chevron_right));
    await tester.pumpAndSettle();

    expect(button(tester).localFile, isNull);
    expect(find.text(l10n.fwuDescLocalFile('my-firmware.tgz')), findsNothing);

    await closeDevice(tester, device);
  });
}
