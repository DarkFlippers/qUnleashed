import 'dart:async';
import 'dart:io' as io;

import 'package:flipperlib/flipperlib.dart' hide DateTime;
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/archive/category.dart';
import 'package:qunleashed/components/archive/models/key.dart';
import 'package:qunleashed/components/archive/parser.dart';
import 'package:qunleashed/services/emulate/service.dart';
import 'package:qunleashed/services/home_widget/widget_key.dart';
import 'package:qunleashed/services/telemetry/scrub.dart';

import 'fake_app_client.dart';
import 'kept_lines.dart';

/// A `.t5577` dump in the rfid category: listed beside the cards, described
/// by its configuration word, and opened in the T5577 app rather than
/// emulated.
///
/// The firmware's `documentation/file_formats/T5577FileFormat.md` is the
/// format, and its example is [_example] here.
void main() {
  group('the rfid category', () {
    test('claims the extension', () {
      expect(ArchiveCategory.fromExtension('t5577'), ArchiveCategory.rfid);
      expect(ArchiveCategory.rfid.matchExtension('Badge.T5577'), 't5577');
    });

    // An ArchiveKey built without an extension takes the category's first,
    // and the home-screen widget's WidgetKey.toArchiveKey() builds them that
    // way: with the dump first, a pinned card would start the T5577 app.
    test('keeps the card as the extension a key defaults to', () {
      expect(ArchiveCategory.rfid.extension, 'rfid');
    });
  });

  group('parsing a dump', () {
    test('types it as the chip and summarises block 0', () {
      final meta = parseArchiveKeyMetaContent(ArchiveCategory.rfid, _example);

      expect(meta.protocol, 'T5577');
      expect(meta.extra, 'Manchester RF/64');
      expect(meta.meta, {'key_type': 'T5577', 'data': 'Manchester RF/64'});
    });

    // HID Prox's configuration: a second modulation and a second rate, so a
    // decoder that read either field from the wrong bits cannot pass both.
    test('reads modulation and bit rate from their own fields', () {
      final meta = parseArchiveKeyMetaContent(
        ArchiveCategory.rfid,
        _dump(block0: '00 10 70 60'),
      );

      expect(meta.extra, 'FSK2a RF/50');
    });

    // FDX-B's. Diphase is Manchester and biphase together, so a decoder that
    // tests the Manchester bit, or masks the field short of bit 16, calls
    // this Manchester - the trap the firmware's header warns about.
    test('reads the modulation as the whole field', () {
      final meta = parseArchiveKeyMetaContent(
        ArchiveCategory.rfid,
        _dump(block0: '00 09 80 80'),
      );

      expect(meta.extra, 'Diphase RF/32');
    });

    // A block the list does not name is padding whatever its key holds.
    test('says nothing about a block 0 the chip never gave', () {
      final meta = parseArchiveKeyMetaContent(
        ArchiveCategory.rfid,
        _dump(block0: '00 14 80 50', read: '1 2'),
      );

      expect(meta.protocol, 'T5577');
      expect(meta.extra, isNull);
      expect(meta.meta, {'key_type': 'T5577'});
    });

    // Zero is what a failed read leaves, not a configuration.
    test('says nothing about a block 0 of zero', () {
      final meta = parseArchiveKeyMetaContent(
        ArchiveCategory.rfid,
        _dump(block0: '00 00 00 00'),
      );

      expect(meta.extra, isNull);
    });

    test('says nothing about a modulation the chip leaves reserved', () {
      final meta = parseArchiveKeyMetaContent(
        ArchiveCategory.rfid,
        _dump(block0: '00 14 F0 50'),
      );

      expect(meta.protocol, 'T5577');
      expect(meta.extra, isNull);
    });

    test('leaves a card a card', () {
      final meta = parseArchiveKeyMetaContent(
        ArchiveCategory.rfid,
        'Filetype: Flipper RFID key\n'
        'Version: 1\n'
        'Key type: EM4100\n'
        'Data: 1C 69 CE 15 52\n',
      );

      expect(meta.protocol, 'EM4100');
      expect(meta.extra, '1C 69 CE 15 52');
    });
  });

  group('a dump as a key', () {
    final dump = _key('t5577');
    final card = _key('rfid');

    // The literal, once: the path is a fact shared with the firmware, and an
    // assertion against the constant would pass with it wrong.
    test('opens in the T5577 app', () {
      expect(dump.hasExtensionApp, isTrue);
      expect(dump.appName, '/ext/apps/RFID/t5577.fap');
      // The home-screen widget's picker and the pin action keep a key only
      // when this is rpc, and the widget's stored key does not carry the
      // extension - so this is also what keeps a dump off the home screen.
      expect(
        dump.launchMethod,
        LaunchMethod.app,
        reason: 'a pinned dump would come back as a card',
      );
    });

    // The emulate page re-resolves with a protocol read from the file when
    // the category has protocol rules. rfid has none today; this is for the
    // day it does, when such a rule must not send a dump to the RPC scene.
    test('opens there whatever protocol is read for it', () {
      expect(dump.copyWith(protocol: 'EM4100').launchMethod, LaunchMethod.app);
    });

    // The widget does not store the extension. Read back as the category's
    // first, a dump would come back a card - and be emulated as one.
    test('keeps its extension through a home-screen widget', () {
      final back = WidgetKey.fromArchiveKey(dump).toArchiveKey();

      expect(back.extension, 't5577');
      expect(back.hasExtensionApp, isTrue);
    });

    test('is drawn as a chip', () {
      expect(dump.asset, 'assets/ic/fileformat/t5577.svg');
    });

    test('leaves the card to the 125 kHz RFID scene', () {
      expect(card.hasExtensionApp, isFalse);
      expect(card.appName, '125 kHz RFID');
      expect(card.launchMethod, LaunchMethod.rpc);
      expect(card.asset, ArchiveCategory.rfid.asset);
    });
  });

  // An SVG that is not there renders nothing and logs nothing. On disk is in
  // the bundle because pubspec.yaml bundles the whole folder.
  test('every icon a category draws a file with exists', () {
    for (final category in ArchiveCategory.values) {
      for (final asset in [
        category.asset,
        ...category.extensionAssets.values,
      ]) {
        expect(io.File(asset).existsSync(), isTrue, reason: asset);
      }
    }
  });

  group('opening a dump on the Flipper', () {
    late FakeAppClient client;
    late EmulateService service;

    setUp(() {
      recordKeptLines();
      client = FakeAppClient();
      service = EmulateService(client: client);
    });
    tearDown(() => client.close());

    // The service holds the rule, not only the callers' filters: the app has
    // no RPC scene to load a dump into.
    test('refuses to emulate it', () async {
      final result = await service.start(_key('t5577'));

      expect(result.error, EmulateError.notEmulatable);
      expect(client.calls, isEmpty);
    });

    test('hands it to the app as its argument', () async {
      final result = await service.launchApp(_key('t5577'));

      expect(result.isOk, isTrue);
      expect(client.calls, [
        'appStart($t5577AppPath, /ext/lfrfid/badge.t5577)',
      ]);
    });

    // What a start of a .fap that is not there comes back as over RPC. It
    // has other causes too, so the stat is what says which it was.
    group('when the start is refused as invalid', () {
      setUp(
        () => client.startThrows = rpcFailure(
          FlipperRpcInvalidParametersException.new,
        ),
      );

      test('says the app is missing when the SD card has none', () async {
        client.statThrows = rpcFailure(FlipperRpcStorageNotExistException.new);

        final result = await service.launchApp(_key('t5577'));

        expect(result.error, EmulateError.appMissing);
        expect(client.calls, [
          'appStart($t5577AppPath, /ext/lfrfid/badge.t5577)',
          'storageStat($t5577AppPath)',
        ]);
      });

      test('says it failed to start when the app is there', () async {
        final result = await service.launchApp(_key('t5577'));

        expect(result.error, EmulateError.appStartFailed);
        expect(client.calls, contains('storageStat($t5577AppPath)'));
      });

      // Nobody said it was missing, so it is not called missing - and the
      // stat's failure goes into the start's line, not a second one of its
      // own. Content rather than a count: LogService folds a repeated body.
      test('says it failed to start when the stat fails too', () async {
        client.statThrows = StateError('transport is gone');

        final result = await service.launchApp(_key('t5577'));

        expect(result.error, EmulateError.appStartFailed);
        expect(client.calls, contains('storageStat($t5577AppPath)'));
        final stat = keptLines.where((l) => l.contains('transport is gone'));
        expect(stat, isNotEmpty);
        expect(
          stat,
          everyElement(contains('launchApp failed for rfid .t5577')),
        );
      });

      // A category's own app is started by name and never looked for: only
      // a file handed to another app's path costs the extra round trip.
      test('does not look for the category\'s own app', () async {
        final infrared = ArchiveKey(
          name: 'tv',
          category: ArchiveCategory.infrared,
          state: ArchiveKeyState.synced,
        );

        final result = await service.launchApp(infrared);

        expect(result.error, EmulateError.appStartFailed);
        expect(client.calls, hasLength(1));
      });
    });

    // No answer says nothing about the file - a timeout is most often the
    // Flipper asking about an API mismatch on its own screen - and a stat
    // would only add its own wait to the spinner.
    test('does not look for the app after a start that timed out', () async {
      client.startThrows = TimeoutException('no answer');

      final result = await service.launchApp(_key('t5577'));

      expect(result.error, EmulateError.appStartFailed);
      expect(client.calls, hasLength(1));
    });
  });

  test('a dump named bare goes out of the log nameless', () {
    expect(
      Scrub.outbound('[Archive] restore Office.t5577 failed: timeout'),
      '[Archive] restore <name>.t5577 failed: timeout',
    );
  });
}

ArchiveKey _key(String extension) => ArchiveKey(
  name: 'badge',
  category: ArchiveCategory.rfid,
  state: ArchiveKeyState.synced,
  extension: extension,
);

/// The format document's own example: ASK/Manchester at RF/64, two data
/// blocks, password enabled.
const _example = '''
Filetype: Flipper T5577 dump
Version: 1
# Block 0: ASK/Manchester, RF/64, 2 data blocks, password enabled
Page 0 blocks read: 0 1 2 7
Page 0 Block 0: 00 14 80 50
Page 0 Block 1: 12 34 56 78
Page 0 Block 2: 9A BC DE F0
Page 0 Block 3: 00 00 00 00
Page 0 Block 4: 00 00 00 00
Page 0 Block 5: 00 00 00 00
Page 0 Block 6: 00 00 00 00
Page 0 Block 7: 0C 0D 0E 0F
Page 1 blocks read: 0 1
Page 1 Block 0: E0 15 00 1A
Page 1 Block 1: 20 24 10 00
Page 1 Block 2: 00 00 00 00
Page 1 Block 3: 00 00 00 00
Password: 0C 0D 0E 0F
''';

/// A dump with no comment, so the summary can only have come from block 0.
String _dump({required String block0, String read = '0 1'}) =>
    '''
Filetype: Flipper T5577 dump
Version: 1
Page 0 blocks read: $read
Page 0 Block 0: $block0
Page 1 blocks read:
''';
