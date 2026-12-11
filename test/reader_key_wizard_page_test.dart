// Learn Reader Keys as the user drives it: a UID that will not do is said and
// starts nothing, Done finishes the round, a found key is one tap from the
// next round and the key just refused is not offered again, and a failure
// that trying again cannot fix offers no retry.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/mifare/mfc_dump.dart';
import 'package:qunleashed/pages/tools/mifare/mfkey32_api.dart';
import 'package:qunleashed/pages/tools/mifare/reader_auth_log.dart';
import 'package:qunleashed/pages/tools/mifare/reader_key_wizard.dart';
import 'package:qunleashed/pages/tools/mifare/reader_key_wizard_page.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/native.dart';
import 'package:qunleashed/theme/theme.dart';

import 'fake_app_client.dart' show FakeAppClient;
import 'reader_key_wizard_test.dart' show FakeDevice;
import 'recover_reader_keys_test.dart'
    show FakeReaderCrack, FakeReaderKeys, keyHex, line;

const _cuid = 0x11111111;

/// The firmware's part of a round: [lines] appended to the nonce log, and
/// sector 0 key A ending with [ok] and [failed].
void Function(Map<String, String>) _reader(
  List<String> lines, {
  int ok = 0,
  int failed = 0,
}) => (files) {
  files[pathNonceLog] =
      '${files[pathNonceLog] ?? ''}${lines.map((l) => '$l\n').join()}';
  files[pathReaderAuthLog] =
      'Sec 0 key A cuid 11111111 ok $ok failed $failed nested_failed 0\n'
      'End\n';
};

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
    expect(find.text(l10n.rkwHoldStill), findsOneWidget);

    await tester.tap(find.text(l10n.rkwDone));
    await _settle(tester);
    expect(find.text(l10n.rkwRefused(4)), findsOneWidget);

    await tester.tap(find.text(l10n.rkwTryKey(keyHex(1))));
    await _settle(tester);
    expect(find.text(l10n.rkwHoldStill), findsOneWidget);
    expect(h.device.emulating, isNotNull);
    expect(
      MfcDump.parse(h.device.files[h.device.emulating]!).keyOf(0, MfcKeyType.a),
      keyHex(1),
    );

    h.device.onStop = _reader(const [], failed: 1);
    await tester.tap(find.text(l10n.rkwDone));
    await _settle(tester);
    expect(find.text(l10n.rkwTryKey(keyHex(2))), findsOneWidget);
    expect(
      find.text(l10n.rkwTryKey(keyHex(1))),
      findsNothing,
      reason: 'the key just refused sorts behind the rest',
    );
  });

  testWidgets('leaving the page stops the emulation', (tester) async {
    final h = await _started(tester);
    expect(h.device.emulating, isNotNull);

    await tester.pumpWidget(const SizedBox());
    await _settle(tester);

    expect(h.device.stops, 1);
  });

  group('a failure', () {
    testWidgets('that may pass is said, with a retry', (tester) async {
      await _started(tester, setUp: (d) => d.refuseEmulation = true);

      expect(find.text(l10n.rkwErrorEmulate), findsOneWidget);
      expect(find.text(l10n.rkwRetry), findsOneWidget);
    });

    testWidgets('that will not pass is said, without one', (tester) async {
      final h = await _started(
        tester,
        recoverer: FakeReaderCrack(
          onAttack: (_) => throw const NativeEngineUnavailable('no library'),
        ),
        setUp: (d) => d.onStop = _reader([
          line(1, 1, uid: _cuid),
          line(1, 1, uid: _cuid),
        ], failed: 4),
      );
      await tester.tap(find.text(l10n.rkwDone));
      await _settle(tester);

      expect(find.text(l10n.rkwErrorEngine), findsOneWidget);
      expect(find.text(l10n.rkwRetry), findsNothing);
      expect(h.device.stops, 1);
    });
  });
}
