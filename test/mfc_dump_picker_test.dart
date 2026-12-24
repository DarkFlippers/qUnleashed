// The saved dump Classic for registration takes a card from: picked from the
// archive's copy of the Flipper's NFC folder, which may hold hundreds of files
// of every kind. Only MIFARE Classic dumps are offered, a name or a UID finds
// one, and a pick gives the dump's text for the wizard to read its card from.
import 'dart:io';

import 'package:flipperlib/flipperlib.dart' hide File;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/archive/category.dart';
import 'package:qunleashed/components/archive/models/key.dart';
import 'package:qunleashed/pages/archive/mfc_dump_picker.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/telemetry/scrub.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'archive_fakes.dart';
import 'kept_lines.dart';

/// A dump's header: nothing below it is the picker's business.
String _mfc(String uid, String type) => [
  'Filetype: Flipper NFC device',
  'Version: 4',
  'Device type: Mifare Classic',
  'UID: $uid',
  'ATQA: 00 04',
  'SAK: 08',
  'Mifare Classic type: $type',
].join('\n');

const _ntag = 'Filetype: Flipper NFC device\nDevice type: NTAG/Ultralight\n';

/// A Flipper holding [files] in its NFC folder, as the archive's copies do:
/// a local file the device lacks reads as deleted.
class _NfcFlipper with FlipperRpcFake, ArchiveRpcFake {
  _NfcFlipper(this.files);

  final Map<String, String> files;

  @override
  List<Main> framesFor(Main request) {
    if (!request.hasStorageListRequest()) return const [];
    return [
      listingOf({
        '/ext/nfc': [
          for (final MapEntry(:key, :value) in files.entries)
            tag('$key.nfc', size: value.length),
        ],
      }, request.storageListRequest.path),
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ArchiveKey _key(
  String name, {
  String? deviceType = 'Mifare Classic',
  String uid = 'DE AD BE EF',
}) => ArchiveKey(
  name: name,
  category: ArchiveCategory.nfc,
  state: ArchiveKeyState.synced,
  localPath: '/local',
  meta: {'device_type': ?deviceType, 'uid': uid},
);

List<String> _names(List<ArchiveKey> keys) => [for (final k in keys) k.name];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useTempArchiveRoot('mfc_dump_picker');

  group('the dumps offered', () {
    final keys = [
      _key('alpha', uid: '04 A1 B2 C3'),
      _key('ntag', deviceType: 'NTAG/Ultralight'),
      _key('unparsed', deviceType: null),
      _key('Zeta'),
    ];

    test("are the MIFARE Classic ones, in the archive's order", () {
      expect(_names(mfcDumpsMatching(keys, '')), ['alpha', 'Zeta']);
    });

    test('match a name in any case', () {
      expect(_names(mfcDumpsMatching(keys, 'ALP')), ['alpha']);
      expect(_names(mfcDumpsMatching(keys, '  zet ')), ['Zeta']);
    });

    test('match a UID typed with or without spaces', () {
      expect(_names(mfcDumpsMatching(keys, 'a1b2')), ['alpha']);
      expect(_names(mfcDumpsMatching(keys, 'A1 B2')), ['alpha']);
      expect(_names(mfcDumpsMatching(keys, 'be:ef')), ['Zeta']);
    });

    test('match nothing that is neither', () {
      expect(mfcDumpsMatching(keys, 'nothing'), isEmpty);
      expect(
        mfcDumpsMatching(keys, ' : '),
        isEmpty,
        reason: 'no hex to match a UID by',
      );
      expect(
        mfcDumpsMatching(keys, 'ntag'),
        isEmpty,
        reason: 'not a MIFARE Classic dump',
      );
    });
  });

  group('the picker', () {
    ({String name, String text})? picked;
    var popped = false;
    late Directory nfcDir;

    setUp(() {
      SharedPreferences.setMockInitialValues(const {});
      picked = null;
      popped = false;
    });

    Future<void> open(WidgetTester tester, Map<String, String> files) async {
      await mountArchivePage(
        tester,
        client: _NfcFlipper(files),
        seed: (storage) async {
          nfcDir = storage.categoryDir(archiveTestDevice, ArchiveCategory.nfc)
            ..createSync(recursive: true);
          for (final MapEntry(:key, :value) in files.entries) {
            File('${nfcDir.path}${Platform.pathSeparator}$key.nfc')
                .writeAsStringSync(value);
          }
        },
        // The picker's caller is a page pushed over another, as the wizard is
        // over Tools: a pop too many closes it.
        page: (controller, _) => Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (context) => Scaffold(
                    body: TextButton(
                      onPressed: () async {
                        picked = await pickMfcDump(context, controller);
                        popped = true;
                      },
                      child: const Text('open'),
                    ),
                  ),
                ),
              ),
              child: const Text('caller'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('caller'));
      await settle(tester);
      await tester.tap(find.text('open'));
      await settle(tester);
    }

    Future<void> openListed(WidgetTester tester) async {
      await open(tester, {
        'Office card': _mfc('DE AD BE EF', '1K'),
        'gym': _mfc('04 A1 B2 C3 D4 E5 F6', '4K'),
        'Tag': _ntag,
      });
      await runUntil(
        tester,
        () => tester.any(find.text('Office card')),
        reason: 'the dumps never listed',
      );
    }

    testWidgets('lists only the MIFARE Classic dumps, and finds one by UID', (
      tester,
    ) async {
      await openListed(tester);

      expect(find.text('gym'), findsOneWidget);
      expect(find.text('Tag'), findsNothing);
      expect(find.text('04 A1 B2 C3 D4 E5 F6'), findsOneWidget);
      expect(find.text('4K'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'a1b2');
      await tester.pump();
      expect(find.text('gym'), findsOneWidget);
      expect(find.text('Office card'), findsNothing);

      await tester.enterText(find.byType(TextField), 'nothing');
      await tester.pump();
      expect(find.text(l10n.rkwDumpPickNoMatch), findsOneWidget);
    });

    testWidgets("a pick gives the dump's name and text", (tester) async {
      await openListed(tester);

      await tester.tap(find.text('gym'));
      await runUntil(tester, () => popped, reason: 'the picker never closed');

      expect(picked?.name, 'gym');
      expect(picked?.text, _mfc('04 A1 B2 C3 D4 E5 F6', '4K'));
    });

    testWidgets('Back while a dump is read closes the picker, not its page', (
      tester,
    ) async {
      await openListed(tester);

      await tester.tap(find.text('gym'));
      await tester.pageBack();
      await tester.pump();
      expect(popped, isTrue);
      // The read ends while the picker is still on its way out: unpumped, its
      // exit animation has not moved.
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }
      // Until every route has finished leaving: a popped one stays in the tree
      // a frame past its animation.
      await tester.pumpAndSettle();

      expect(picked, isNull);
      expect(find.text('open'), findsOneWidget);
    });

    testWidgets('a dump gone from the phone says so, and stays open', (
      tester,
    ) async {
      recordKeptLines();
      await openListed(tester);
      File('${nfcDir.path}${Platform.pathSeparator}Office card.nfc')
          .deleteSync();

      await tester.tap(find.text('Office card'));
      await runUntil(
        tester,
        () => tester.any(find.text(l10n.rkwDumpUnreadable('Office card'))),
        reason: 'the unreadable dump was never said',
      );
      expect(popped, isFalse);
      expect(find.text(l10n.rkwDumpPickTitle), findsOneWidget);
      // By its path, where the scrubber can find the whole of its name.
      final line = keptAbout('[MfcDumpPicker]').single;
      expect(line, contains('/ext/nfc/Office card.nfc'));
      expect(Scrub.outbound(line), isNot(contains('Office')));
    });

    testWidgets('no dump says so once the archive is read, and offers a sync', (
      tester,
    ) async {
      await open(tester, {'Tag': _ntag});
      await runUntil(
        tester,
        () => tester.any(find.text(l10n.rkwDumpPickEmpty)),
        reason: 'the empty archive was never said',
      );

      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text(l10n.rkwDumpPickEmptyHint), findsOneWidget);
      expect(find.text(l10n.commonSync), findsOneWidget);
    });
  });
}
