import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/archive/category.dart';
import 'package:qunleashed/components/archive/models/key.dart';
import 'package:qunleashed/pages/archive/home_widget/picker_page.dart';
import 'package:qunleashed/pages/archive/overview/controller.dart';
import 'package:qunleashed/pages/archive/overview/widgets/key_actions_sheet.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/services/home_widget/service.dart';
import 'package:qunleashed/services/localization/l10n.dart';

import 'archive_fakes.dart';
import 'firmware_fixture.dart';
import 'kept_lines.dart';

const _channel = MethodChannel('qunleashed/home_widget');

/// An archive holding [keys], as if they had been scanned.
class _Archive extends ArchiveController {
  _Archive(this.keys, {required super.client});

  final List<ArchiveKey> keys;

  /// Holds every read until it completes.
  Completer<void>? gate;

  @override
  Future<List<int>?> readKeyBytes(ArchiveKey k) async {
    await gate?.future;
    return super.readKeyBytes(k);
  }

  @override
  List<ArchiveKey> keysFor(ArchiveCategory cat) => [
    for (final k in keys)
      if (k.category == cat) k,
  ];
}

ArchiveKey _key(String name, ArchiveCategory cat, {String? protocol}) =>
    ArchiveKey(
      name: name,
      category: cat,
      state: ArchiveKeyState.synced,
      protocol: protocol,
    );

const _remote =
    'Filetype: IR signals file\nVersion: 1\n'
    'name: Power\ntype: parsed\n'
    'name: Mute\ntype: parsed\n';

void main() {
  late DeviceController device;
  late FakeFlipperClient flipper;

  /// What Android was asked to put on a widget, by either way in.
  late List<Map<Object?, Object?>> stored;

  setUp(() {
    recordKeptLines();
    (device, flipper) = mountedDevice();
    flipper.arriveQuietly();
    stored = [];
    HomeWidgetService.instance.debugSupported = true;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      if (call.method == 'configure' || call.method == 'pin') {
        stored.add(call.arguments as Map<Object?, Object?>);
      }
      return call.method == 'pin' ? true : null;
    });
    addTearDown(() {
      HomeWidgetService.instance.debugSupported = null;
      messenger.setMockMethodCallHandler(_channel, null);
    });
  });

  Future<void> open(
    WidgetTester tester,
    List<ArchiveKey> keys, {
    Completer<void>? gate,
  }) async {
    final archive = _Archive(keys, client: flipper)..gate = gate;
    addTearDown(archive.dispose);
    await tester.pumpWidget(
      wrapWithDevice(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) =>
                    HomeWidgetPickerPage(widgetId: 7, controller: archive),
              ),
            ),
            child: const Text('home'),
          ),
        ),
        device,
      ),
    );
    await tester.tap(find.text('home'));
    await tester.pumpAndSettle();
  }

  Future<void> choose(WidgetTester tester, String text) async {
    await tester.tap(find.text(text));
    await settle(tester);
    await tester.pumpAndSettle();
  }

  testWidgets('lists remotes and Sub-GHz files of a known protocol', (
    tester,
  ) async {
    await open(tester, [
      _key('gate', .subghz, protocol: 'Princeton'),
      _key('raw', .subghz, protocol: 'RAW'),
      _key('pager', .subghz, protocol: 'iDo 117/111'),
      _key('TV', .infrared, protocol: 'NEC'),
      _key('script', .badusb),
    ]);

    expect(find.text('gate'), findsOneWidget);
    expect(find.text('raw'), findsOneWidget);
    expect(find.text('TV'), findsOneWidget);
    expect(find.text('pager'), findsNothing);
    expect(find.text('script'), findsNothing);
    await closeDevice(tester, device);
  });

  testWidgets('a fixed code is taken without a question', (tester) async {
    await open(tester, [_key('gate', .subghz, protocol: 'Princeton')]);
    await choose(tester, 'gate');

    expect(stored.single['remotePath'], '/ext/subghz/gate.sub');
    expect(stored.single['widgetId'], 7);
    expect(find.text('home'), findsOneWidget);
    await closeDevice(tester, device);
  });

  testWidgets('a remote asks for its button and stores it', (tester) async {
    flipper.bodies['/ext/infrared/TV.ir'] = _remote;
    await open(tester, [_key('TV', .infrared)]);
    await choose(tester, 'TV');
    expect(stored, isEmpty);

    await choose(tester, 'Mute');
    expect(stored.single['buttonName'], 'Mute');
    expect(find.text('home'), findsOneWidget);
    await closeDevice(tester, device);
  });

  testWidgets('going back from the buttons leaves the list open', (
    tester,
  ) async {
    flipper.bodies['/ext/infrared/TV.ir'] = _remote;
    await open(tester, [_key('TV', .infrared)]);
    await choose(tester, 'TV');
    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(stored, isEmpty);
    expect(find.text('TV'), findsOneWidget);

    // And it can still be chosen.
    await choose(tester, 'TV');
    expect(find.text('Mute'), findsOneWidget);
    await closeDevice(tester, device);
  });

  testWidgets('a remote with no buttons says so', (tester) async {
    flipper.bodies['/ext/infrared/TV.ir'] = 'Filetype: IR signals file\n';
    await open(tester, [_key('TV', .infrared)]);
    await choose(tester, 'TV');

    expect(find.text(l10nGlobal.homeWidgetNoButtons), findsOneWidget);
    expect(stored, isEmpty);
    await drainToast(tester);
    await closeDevice(tester, device);
  });

  testWidgets('a remote that cannot be read says so', (tester) async {
    flipper.readFailures.add('/ext/infrared/TV.ir');
    await open(tester, [_key('TV', .infrared)]);
    await choose(tester, 'TV');

    expect(
      find.textContaining(l10nGlobal.archiveCouldNotRead('TV.ir')),
      findsOneWidget,
    );
    expect(stored, isEmpty);
    await drainToast(tester);
    await closeDevice(tester, device);
  });

  for (final cat in [ArchiveCategory.subghz, ArchiveCategory.wardriving]) {
    testWidgets('a rolling code in ${cat.name} is added only when agreed to', (
      tester,
    ) async {
      await open(tester, [_key('gate', cat, protocol: 'KeeLoq')]);
      await choose(tester, 'gate');
      expect(
        find.text(l10nGlobal.homeWidgetRollingBody('KeeLoq')),
        findsOneWidget,
      );
      await choose(tester, l10nGlobal.commonCancel);
      expect(stored, isEmpty);

      await choose(tester, 'gate');
      await choose(tester, l10nGlobal.homeWidgetRollingAdd);
      expect(stored, hasLength(1));
      await closeDevice(tester, device);
    });
  }

  // The protocol is known only once the file is read, and a file that has not
  // been synced yet was not.
  testWidgets('a file not read yet is read before it is taken', (tester) async {
    flipper.bodies['/ext/subghz/gate.sub'] = 'Protocol: Somfy Telis\n';
    await open(tester, [_key('gate', .subghz)]);
    await choose(tester, 'gate');

    expect(
      find.text(l10nGlobal.homeWidgetRollingBody('Somfy Telis')),
      findsOneWidget,
    );
    await choose(tester, l10nGlobal.commonCancel);
    await closeDevice(tester, device);
  });

  for (final cat in [ArchiveCategory.subghz, ArchiveCategory.wardriving]) {
    testWidgets('a fixed code in ${cat.name} not read yet is taken', (
      tester,
    ) async {
      final key = _key('gate', cat);
      flipper.bodies[key.remotePath] = 'Protocol: Princeton\n';
      await open(tester, [key]);
      await choose(tester, 'gate');

      expect(stored.single['remotePath'], key.remotePath);
      await closeDevice(tester, device);
    });
  }

  // A Sub-GHz file, because a second button page is refused by `pushPage` too.
  testWidgets('a second tap while the file is read asks once', (tester) async {
    flipper.bodies['/ext/subghz/gate.sub'] = 'Protocol: KeeLoq\n';
    final gate = Completer<void>();
    await open(tester, [_key('gate', .subghz)], gate: gate);
    await choose(tester, 'gate');
    await choose(tester, 'gate');
    gate.complete();
    await settle(tester);
    await tester.pumpAndSettle();

    expect(
      find.text(l10nGlobal.homeWidgetRollingBody('KeeLoq')),
      findsOneWidget,
    );
    await closeDevice(tester, device);
  });

  testWidgets('a file that turns out receive-only is refused', (tester) async {
    flipper.bodies['/ext/subghz/gate.sub'] = 'Protocol: iDo 117/111\n';
    await open(tester, [_key('gate', .subghz)]);
    await choose(tester, 'gate');

    expect(find.text(l10nGlobal.homeWidgetCannotSend), findsOneWidget);
    expect(stored, isEmpty);
    await drainToast(tester);
    await closeDevice(tester, device);
  });

  testWidgets('pinning from the key menu asks the same', (tester) async {
    flipper.bodies['/ext/infrared/TV.ir'] = _remote;
    final archive = _Archive(const [], client: flipper);
    addTearDown(archive.dispose);
    await tester.pumpWidget(
      wrapWithDevice(
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  KeyActionsSheet.show(context, archive, _key('TV', .infrared)),
              child: const Text('menu'),
            ),
          ),
        ),
        device,
      ),
    );
    await choose(tester, 'menu');
    await choose(tester, l10nGlobal.homeWidgetPin);
    await choose(tester, 'Power');

    expect(stored.single['buttonName'], 'Power');
    await closeDevice(tester, device);
  });
}
