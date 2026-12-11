// Learn Reader Keys as the user drives it: a UID that will not do, or no
// Flipper, is said and starts nothing; Done finishes the round; a found key is
// one tap from the next round, the key just refused sorting behind the rest;
// Save names the card once, never over another file, even from a failure;
// and a failure that trying again cannot fix offers no retry.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/dialogs/name.dart';
import 'package:qunleashed/pages/tools/mifare/mfc_dump.dart';
import 'package:qunleashed/pages/tools/mifare/reader_key_wizard.dart';
import 'package:qunleashed/pages/tools/mifare/reader_key_wizard_page.dart';
import 'package:qunleashed/services/emulate/service.dart' show EmulateError;
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/native.dart';
import 'package:qunleashed/theme/theme.dart';

import 'fake_app_client.dart' show FakeAppClient;
import 'reader_key_wizard_test.dart' show FakeDevice, authLine, readerRound;
import 'recover_reader_keys_test.dart'
    show FakeReaderCrack, FakeReaderKeys, keyHex, line;

const _cuid = 0x11111111;

/// Sector 0 key A ending with [ok] and [failed], the reader making [lines].
void Function(Map<String, String>) _reader(
  List<String> lines, {
  int ok = 0,
  int failed = 0,
}) => readerRound(lines, [authLine(0, 'A', ok: ok, failed: failed)]);

/// Two halves the fake crack opens to key [id].
List<String> _twice(int id) => [
  line(id, id, uid: _cuid),
  line(id, id, uid: _cuid),
];

class _Harness {
  _Harness({FakeReaderCrack? recoverer})
    : recoverer = recoverer ?? FakeReaderCrack();

  final device = FakeDevice();
  final FakeReaderCrack recoverer;
  final client = FakeAppClient();
  final built = <(List<int>, MfcType)>[];

  Widget page() => MaterialApp(
    theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
    home: ReaderKeyWizardPage(
      client: client,
      wizardFor: (uid, type) {
        built.add((uid, type));
        return ReaderKeyWizard(
          device: device,
          uid: uid,
          type: type,
          recoverer: recoverer,
          filterOver: FakeReaderKeys.new,
        );
      },
    ),
  );
}

/// The fake Flipper answers in microtasks and zero timers; the spinner of a
/// busy round never settles, so this pumps rather than settling.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump();
  }
}

Future<_Harness> _started(
  WidgetTester tester, {
  FakeReaderCrack? recoverer,
  void Function(FakeDevice device)? setUp,
}) async {
  final h = _Harness(recoverer: recoverer);
  addTearDown(h.client.close);
  setUp?.call(h.device);
  await tester.pumpWidget(h.page());
  await tester.enterText(find.byType(TextField), '11 11 11 11');
  await tester.tap(find.text(l10n.rkwStart));
  await _settle(tester);
  return h;
}

/// A finished round, from a reader that tried key 1 and was refused.
Future<_Harness> _roundDone(WidgetTester tester) async {
  final h = await _started(
    tester,
    setUp: (d) => d.onStop = _reader(_twice(1), failed: 2),
  );
  await tester.tap(find.text(l10n.rkwDone));
  await _settle(tester);
  return h;
}

/// Saves under [name] through the dialog.
Future<void> _saveAs(WidgetTester tester, String name) async {
  await tester.tap(find.text(l10n.rkwSave));
  await tester.pumpAndSettle();
  await tester.enterText(
    find.descendant(
      of: find.byType(QNameDialog),
      matching: find.byType(TextField),
    ),
    name,
  );
  await tester.tap(
    find.descendant(
      of: find.byType(QNameDialog),
      matching: find.text(l10n.rkwSave),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  test('a UID is 4 or 7 bytes of hex, spaced or not', () {
    expect(parseUid('11 22 33 4f'), [0x11, 0x22, 0x33, 0x4F]);
    expect(parseUid('04:A1:B2:F3:C4:D5:E6'), [
      4,
      0xA1,
      0xB2,
      0xF3,
      0xC4,
      0xD5,
      0xE6,
    ]);
    expect(parseUid('112233'), isNull);
    expect(parseUid('1122334455'), isNull);
    expect(parseUid('1122334G'), isNull);
    expect(parseUid('88 22 33 44'), isNull, reason: 'a cascade tag');
    expect(parseUid('04 A1 B2 88 C4 D5 E6'), isNull);
    expect(parseUid('04 88 B2 F3 C4 D5 E6'), hasLength(7));
  });

  testWidgets('a UID that will not do is said, and starts nothing', (
    tester,
  ) async {
    final h = _Harness();
    addTearDown(h.client.close);
    await tester.pumpWidget(h.page());

    await tester.enterText(find.byType(TextField), '1122');
    await tester.tap(find.text(l10n.rkwStart));
    await _settle(tester);

    expect(find.text(l10n.rkwUidInvalid), findsOneWidget);
    expect(h.built, isEmpty);
  });

  testWidgets('Enter and a tap in one frame build one wizard', (tester) async {
    final h = _Harness();
    addTearDown(h.client.close);
    await tester.pumpWidget(h.page());

    await tester.enterText(find.byType(TextField), '11 11 11 11');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.tap(find.text(l10n.rkwStart), warnIfMissed: false);
    await _settle(tester);

    expect(h.built, hasLength(1));
  });

  testWidgets('no Flipper is said, and starts nothing', (tester) async {
    final h = _Harness();
    addTearDown(h.client.close);
    h.client.connected = false;
    await tester.pumpWidget(h.page());

    await tester.enterText(find.byType(TextField), '11 11 11 11');
    await tester.tap(find.text(l10n.rkwStart));
    await _settle(tester);

    expect(find.text(l10n.mfErrorNotConnected), findsOneWidget);
    expect(h.built, isEmpty);
  });

  testWidgets('a round runs from the UID to a key to try', (tester) async {
    final h = _Harness();
    addTearDown(h.client.close);
    h.device.onStop = _reader([
      line(1, 2, uid: _cuid),
      line(1, 2, uid: _cuid),
    ], failed: 4);
    await tester.pumpWidget(h.page());

    await tester.enterText(find.byType(TextField), '11 11 11 11');
    await tester.tap(find.text('4K'));
    await tester.pump();
    await tester.tap(find.text(l10n.rkwStart));
    await _settle(tester);

    expect(h.built.single.$1, [0x11, 0x11, 0x11, 0x11]);
    expect(h.built.single.$2, MfcType.classic4k);
    expect(
      MfcDump.parse(h.device.files[h.device.emulating]!).type,
      MfcType.classic4k,
    );
    expect(find.text(l10n.rkwHoldStill), findsOneWidget);

    await tester.tap(find.text(l10n.rkwDone));
    await _settle(tester);
    expect(find.text(l10n.rkwRefused(4)), findsOneWidget);
    expect(find.text(l10n.rkwNextKey(keyHex(1))), findsOneWidget);

    await tester.tap(find.text(l10n.rkwTryThisKey));
    await _settle(tester);
    expect(find.text(l10n.rkwHoldStill), findsOneWidget);
    expect(
      MfcDump.parse(h.device.files[h.device.emulating]!).keyOf(0, MfcKeyType.a),
      keyHex(1),
    );

    h.device.onStop = _reader(const [], failed: 1);
    await tester.tap(find.text(l10n.rkwDone));
    await _settle(tester);
    expect(
      find.text(l10n.rkwNextKey(keyHex(2))),
      findsOneWidget,
      reason: 'the key just refused sorts behind the rest',
    );
  });

  testWidgets('the one key cracked, once refused, is not offered again', (
    tester,
  ) async {
    final h = await _roundDone(tester);
    await tester.tap(find.text(l10n.rkwTryThisKey));
    await _settle(tester);

    h.device.onStop = _reader(const [], failed: 1);
    await tester.tap(find.text(l10n.rkwDone));
    await _settle(tester);

    expect(find.text(l10n.rkwTryThisKey), findsNothing);
    expect(find.text(l10n.rkwNoCandidate), findsOneWidget);
  });

  testWidgets('a sector reached only nested is offered the key another '
      'opened', (tester) async {
    final h = await _roundDone(tester);
    await tester.tap(find.text(l10n.rkwTryThisKey));
    await _settle(tester);

    h.device.onStop = readerRound(const [], [
      authLine(0, 'A', ok: 1),
      authLine(14, 'B', nested: 2),
    ]);
    await tester.tap(find.text(l10n.rkwDone));
    await _settle(tester);
    expect(find.text(l10n.rkwOtherKey(keyHex(1))), findsOneWidget);

    await tester.tap(find.text(l10n.rkwTryThisKey));
    await _settle(tester);
    expect(
      MfcDump.parse(h.device.files[h.device.emulating]!)
          .keyOf(14, MfcKeyType.b),
      keyHex(1),
    );
  });

  testWidgets('getting the Flipper ready is not said to be reading a round', (
    tester,
  ) async {
    await _started(tester, setUp: (d) => d.holdWrite = Completer());

    expect(find.text(l10n.rkwStarting), findsOneWidget);
    expect(find.text(l10n.rkwWorking), findsNothing);
  });

  testWidgets('leaving the page stops the emulation', (tester) async {
    final h = await _started(tester);
    expect(h.device.emulating, isNotNull);

    await tester.pumpWidget(const SizedBox());
    await _settle(tester);

    expect(h.device.stops, 1);
  });

  group('Save', () {
    testWidgets('names the card once, offering its UID', (tester) async {
      final h = await _roundDone(tester);

      await tester.tap(find.text(l10n.rkwSave));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(QNameDialog),
          matching: find.text('11111111'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text(l10n.commonCancel));
      await tester.pumpAndSettle();
      final writes = h.device.writes;

      await _saveAs(tester, 'door.nfc');

      expect(h.device.files.keys, contains('/ext/nfc/door.nfc'));
      expect(find.text(l10n.rkwSaved('door.nfc')), findsOneWidget);
      expect(h.device.writes, writes + 1);
    });

    testWidgets('never over a file, and says when it fails', (tester) async {
      final h = await _roundDone(tester);
      h.device.files['/ext/nfc/door.nfc'] = 'mine';

      await _saveAs(tester, 'door');
      expect(find.text(l10n.rkwSaveExists), findsOneWidget);
      expect(h.device.files['/ext/nfc/door.nfc'], 'mine');

      h.device.failWrites = true;
      await _saveAs(tester, 'door2');
      expect(find.text(l10n.rkwErrorStorage), findsOneWidget);
    });
  });

  group('a failure', () {
    testWidgets('that may pass is said, with a retry and a save', (
      tester,
    ) async {
      final h = await _started(
        tester,
        setUp: (d) => d.refuse = EmulateError.busy,
      );

      expect(find.text(l10n.rkwErrorBusy), findsOneWidget);
      expect(find.text(l10n.rkwSave), findsOneWidget);

      h.device.refuse = null;
      await tester.tap(find.text(l10n.commonRetry));
      await _settle(tester);
      expect(find.text(l10n.rkwHoldStill), findsOneWidget);
    });

    testWidgets('that will not pass is said, without one', (tester) async {
      final h = await _started(
        tester,
        recoverer: FakeReaderCrack(
          onAttack: (_) => throw const NativeEngineUnavailable('no library'),
        ),
        setUp: (d) => d.onStop = _reader(_twice(1), failed: 4),
      );
      await tester.tap(find.text(l10n.rkwDone));
      await _settle(tester);

      expect(find.text(l10n.rkwErrorEngine), findsOneWidget);
      expect(find.text(l10n.commonRetry), findsNothing);
      expect(find.text(l10n.rkwSave), findsOneWidget);
      expect(h.device.stops, 1);
    });
  });
}
