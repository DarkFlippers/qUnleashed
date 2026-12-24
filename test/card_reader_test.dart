// Reading the card held to the Flipper for Classic for registration: the NFC
// app is opened over RPC with no file, sent "read_uid", and answers with one
// line once a card is there. The app is closed again however the read ends: left
// open, the capture after it would find the Flipper busy.
import 'package:flipperlib/flipperlib.dart' hide DateTime;
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/mifare/card_reader.dart';

import 'fake_app_client.dart';
import 'kept_lines.dart';

void main() {
  group('the reply', () {
    test('gives the UID, the ATQA high byte first, and the SAK', () {
      final card = parseHeldCard('Card uid 04A1B2C3D4E5F6 atqa 0044 sak 18');

      expect(card?.uid, [0x04, 0xA1, 0xB2, 0xC3, 0xD4, 0xE5, 0xF6]);
      expect(card?.atqa, [0x00, 0x44]);
      expect(card?.sak, 0x18);
    });

    test('takes a 4- or a 10-byte UID', () {
      expect(parseHeldCard('Card uid DEADBEEF atqa 0004 sak 08')?.uid, [
        0xDE,
        0xAD,
        0xBE,
        0xEF,
      ]);
      expect(
        parseHeldCard('Card uid 00112233445566778899 atqa 0004 sak 08')?.uid,
        hasLength(10),
      );
    });

    test('is nothing else', () {
      for (final reply in [
        '',
        'Sec 1 key A ok',
        'Card uid DEADBE atqa 0004 sak 08',
        'Card uid DEADBEEF atqa 04 sak 08',
        'Card uid DEADBEEF atqa 0004 sak 8',
        'Card uid deadbeef atqa 0004 sak 08',
        'Card uid DEADBEEF atqa 0004 sak 08 extra',
      ]) {
        expect(parseHeldCard(reply), isNull, reason: reply);
      }
    });
  });

  group('a read', () {
    late FakeAppClient client;
    late FlipperCardReader reader;

    setUp(() {
      client = FakeAppClient();
      reader = FlipperCardReader(client);
    });
    tearDown(() => client.close());

    test('opens the NFC app, asks for a card, and closes the app', () async {
      client.onExchange = (_) =>
          client.push('Card uid DEADBEEF atqa 0004 sak 08');

      final card = await reader.read();

      expect(card?.uid, [0xDE, 0xAD, 0xBE, 0xEF]);
      expect(client.calls, [
        'appStart(NFC, RPC)',
        'appDataExchange($readUidRequest)',
        'appExit',
      ]);
    });

    test("waits past the app's other messages for the card", () async {
      client.onExchange = (_) {
        client
          ..push('Sec 1 key A ok')
          ..push('Card uid DEADBEEF atqa 0004 sak 08');
      };

      expect((await reader.read())?.sak, 0x08);
    });

    test('ends with no card when cancelled, and closes the app', () async {
      client.onExchange = (_) => reader.cancel();

      expect(await reader.read(), isNull);
      expect(client.calls.last, 'appExit');
    });

    test('cancelled before it starts, asks for no card', () async {
      reader.cancel();

      expect(await reader.read(), isNull);
      expect(client.calls, ['appStart(NFC, RPC)', 'appExit']);
    });

    test('says when the firmware cannot read, and closes the app', () async {
      client.exchangeThrows = rpcFailure(FlipperRpcAppCmdErrorException.new);

      await expectLater(reader.read(), _failsWith(CardReadError.firmware));
      expect(client.calls.last, 'appExit');
    });

    test('says when another app is open, and asks nothing', () async {
      client.startThrows = rpcFailure(FlipperRpcAppSystemLockedException.new);

      await expectLater(reader.read(), _failsWith(CardReadError.busy));
      expect(client.calls, ['appStart(NFC, RPC)']);
    });

    test('says when there is no Flipper', () async {
      client.connected = false;

      await expectLater(reader.read(), _failsWith(CardReadError.notConnected));
      expect(client.calls, isEmpty);
    });

    test('fails when the link goes while it waits', () async {
      client.onExchange = (_) => client.drop();

      await expectLater(reader.read(), _failsWith(CardReadError.failed));
    });

    // Before anything waits on the reply: a failure then must still reach the
    // caller, not the zone, and must not read as a cancel.
    test('fails when the link goes as the app opens, asking nothing', () async {
      client.onStart = client.drop;

      await expectLater(reader.read(), _failsWith(CardReadError.failed));
      expect(client.calls, isNot(contains('appDataExchange($readUidRequest)')));
    });

    test('fails when another Flipper takes its place', () async {
      client.onExchange = (_) => client.switchDevice();

      await expectLater(reader.read(), _failsWith(CardReadError.failed));
    });

    test('fails on a request cut by a disconnect', () async {
      client.exchangeThrows = StateError('Disconnected: usb removed');

      await expectLater(reader.read(), _failsWith(CardReadError.failed));
      expect(client.calls.last, 'appExit');
    });

    test('fails on a reply of another shape', () async {
      recordKeptLines();
      client.onExchange = (_) => client.push('Card uid 04A1B2C3? atqa 0004');

      await expectLater(reader.read(), _failsWith(CardReadError.failed));
      expect(client.calls.last, 'appExit');
      // The UID of whatever card was held to it is in there.
      expect(keptAbout('a reply of another shape, 28 long'), hasLength(1));
      expect(keptAbout('04A1B2C3'), isEmpty);
    });
  });
}

Matcher _failsWith(CardReadError error) =>
    throwsA(isA<CardReadException>().having((e) => e.error, 'error', error));
