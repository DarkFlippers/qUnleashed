// The reader-key wizard's rounds, against a Flipper that answers the way the
// Unleashed firmware does when an emulation stops: nonce lines appended to
// `.mfkey32.log`, the auth summary rewritten, and a `.shd` saved when the
// reader wrote to the card.
//
// What goes wrong quietly here: lines from earlier sessions cracked as this
// round's, a stale `.shd` emulated in place of the re-keyed dump, a summary
// left from another emulation read as this one, and a key the reader refused
// offered again.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/mifare/mfc_dump.dart';
import 'package:qunleashed/pages/tools/mifare/mfkey32_api.dart';
import 'package:qunleashed/pages/tools/mifare/reader_auth_log.dart';
import 'package:qunleashed/pages/tools/mifare/reader_key_wizard.dart';

import 'recover_reader_keys_test.dart'
    show FakeReaderCrack, FakeReaderKeys, keyHex, line;

const _uid = [0x11, 0x11, 0x11, 0x11];
const _cuid = 0x11111111;

/// A summary line as the firmware writes it.
String _auth(
  int sector,
  String key, {
  int ok = 0,
  int failed = 0,
  int nested = 0,
}) =>
    'Sec $sector key $key cuid 11111111 ok $ok failed $failed '
    'nested_failed $nested';

class FakeDevice implements ReaderKeyDevice {
  final files = <String, String>{};

  /// What the firmware does as emulation stops: given the files, change them.
  void Function(Map<String, String> files)? onStop;

  String? emulating;
  bool refuseEmulation = false;
  bool failWrites = false;
  int stops = 0;

  @override
  Future<List<int>?> read(String path) async {
    final text = files[path];
    return text == null ? null : utf8.encode(text);
  }

  @override
  Future<int?> size(String path) async {
    final text = files[path];
    return text == null ? null : utf8.encode(text).length;
  }

  @override
  Future<void> write(String path, String text) async {
    if (failWrites) throw StateError('SD card removed');
    files[path] = text;
  }

  @override
  Future<void> delete(String path) async => files.remove(path);

  @override
  Future<bool> startEmulation(String path) async {
    if (refuseEmulation) return false;
    emulating = path;
    return true;
  }

  @override
  Future<void> stopEmulation() async {
    stops++;
    emulating = null;
    onStop?.call(files);
  }
}

/// The firmware's part of a round in which the reader made [lines] and its
/// auths ended as [auths].
void Function(Map<String, String>) _reader(
  List<String> lines,
  List<String> auths,
) => (files) {
  files[pathNonceLog] =
      '${files[pathNonceLog] ?? ''}${lines.map((l) => '$l\n').join()}';
  files[pathReaderAuthLog] = '${[...auths, 'End'].join('\n')}\n';
};

ReaderKeyWizard _wizard(FakeDevice device) {
  final wizard = ReaderKeyWizard(
    device: device,
    uid: _uid,
    recoverer: FakeReaderCrack(),
    filterOver: FakeReaderKeys.new,
  );
  addTearDown(wizard.dispose);
  return wizard;
}

Future<List<ReaderKeySlot>> _round(ReaderKeyWizard wizard) async {
  await wizard.startRound();
  expect(wizard.state, isA<WizardEmulating>());
  await wizard.finishRound();
  final state = wizard.state;
  expect(state, isA<WizardRoundDone>());
  return (state as WizardRoundDone).slots;
}

void main() {
  test(
    'a round emulates the dump and offers the keys the reader used',
    () async {
      final device = FakeDevice()
        ..onStop = _reader(
          [line(1, 1, uid: _cuid), line(1, 1, uid: _cuid)],
          [_auth(0, 'A', failed: 4)],
        );
      final wizard = _wizard(device);

      await wizard.startRound();
      expect(device.emulating, wizard.dumpPath);
      expect(device.files[wizard.dumpPath], wizard.dump.render());
      expect(wizard.dumpPath, '/ext/nfc/.reader_keys/11111111.nfc');

      await wizard.finishRound();
      final slots = (wizard.state as WizardRoundDone).slots;
      expect(slots, hasLength(1));
      expect(slots.single.sector, 0);
      expect(slots.single.keyType, MfcKeyType.a);
      expect(slots.single.candidates, [keyHex(1)]);
      expect(slots.single.opened, isFalse);
      expect(slots.single.dumpKey, 'FFFFFFFFFFFF');
    },
  );

  test(
    'cracks only what this round appended, and only for this card',
    () async {
      final device = FakeDevice()
        ..files[pathNonceLog] =
            '${line(2, 2, uid: _cuid)}\n${line(2, 2, uid: _cuid)}\n'
        ..onStop = _reader(
          [
            line(1, 1, uid: _cuid),
            line(1, 1, uid: _cuid),
            line(3, 3, uid: 0x22222222),
            line(3, 3, uid: 0x22222222),
          ],
          [_auth(0, 'A', failed: 4)],
        );

      final slots = await _round(_wizard(device));

      expect(slots.single.candidates, [keyHex(1)]);
    },
  );

  test('a log replaced since the round began is read whole', () async {
    final device = FakeDevice()..files[pathNonceLog] = 'x' * 4096;
    device.onStop = (files) {
      files.remove(pathNonceLog);
      _reader(
        [line(1, 1, uid: _cuid), line(1, 1, uid: _cuid)],
        [_auth(0, 'A', failed: 4)],
      )(files);
    };

    final slots = await _round(_wizard(device));

    expect(slots.single.candidates, [keyHex(1)]);
  });

  test(
    'a key the reader takes reads as opened, one it refuses is dropped',
    () async {
      final device = FakeDevice()
        ..onStop = _reader(
          [line(1, 2, uid: _cuid), line(1, 2, uid: _cuid)],
          [_auth(0, 'A', failed: 4)],
        );
      final wizard = _wizard(device);
      final first = await _round(wizard);
      expect(first.single.candidates, [keyHex(1), keyHex(2)]);

      wizard.useKey(0, MfcKeyType.a, keyHex(1));
      device.onStop = _reader([], [_auth(0, 'A', failed: 1)]);
      final second = await _round(wizard);
      expect(
        device.files[wizard.dumpPath],
        contains('Block 3: A0 A1 A2 A3 00 01'),
      );
      expect(second.single.opened, isFalse);
      expect(second.single.candidates, [keyHex(2)]);

      wizard.useKey(0, MfcKeyType.a, keyHex(2));
      device.onStop = _reader([], [_auth(0, 'A', ok: 1)]);
      final third = await _round(wizard);
      expect(third.single.opened, isTrue);
      expect(third.single.dumpKey, keyHex(2));
    },
  );

  test('a key the reader wrote is flagged as its own', () async {
    final device = FakeDevice();
    final wizard = _wizard(device);
    final shadowPath = wizard.dumpPath.replaceFirst('.nfc', '.shd');
    device.onStop = (files) {
      files[shadowPath] = MfcDump.parse(files[wizard.dumpPath]!)
          .withKey(1, MfcKeyType.a, 'A1A2A3A4A5A6')
          .render();
      _reader([], [_auth(0, 'A', ok: 1), _auth(1, 'A', ok: 2)])(files);
    };

    final slots = await _round(wizard);

    expect(slots.map((s) => s.readerWroteKey), [false, true]);
    expect(slots.last.dumpKey, 'A1A2A3A4A5A6');
  });

  test('a sector reached only nested says so', () async {
    final device = FakeDevice()
      ..onStop = _reader([], [
        _auth(0, 'A', ok: 1),
        _auth(14, 'A', nested: 2),
        _auth(15, 'A', nested: 2, failed: 1),
      ]);

    final slots = await _round(_wizard(device));

    expect(slots.map((s) => s.nestedOnly), [
      false,
      true,
      false,
    ], reason: 'a plain try at 15 too logged nonces that can crack');
  });

  test("another card's summary holds nothing of this one", () async {
    final device = FakeDevice()
      ..onStop = (files) => files[pathReaderAuthLog] =
          'Sec 0 key A cuid 22222222 ok 1 failed 0 nested_failed 0\nEnd\n';

    expect(await _round(_wizard(device)), isEmpty);
  });

  test(
    'what the reader wrote is kept, and its shadow never outlives it',
    () async {
      final device = FakeDevice();
      final wizard = _wizard(device);
      final shadowPath = wizard.dumpPath.replaceFirst('.nfc', '.shd');
      device.files[shadowPath] = 'left from an earlier session';
      device.onStop = (files) {
        expect(
          files.containsKey(shadowPath),
          isFalse,
          reason: 'deleted at start',
        );
        files[shadowPath] = MfcDump.parse(files[wizard.dumpPath]!)
            .render()
            .replaceFirst(
              RegExp(r'Block 4: .*'),
              'Block 4: 44 44 44 44 44 44 44 44 44 44 44 44 44 44 44 44',
            );
        _reader(
          [line(1, 1, uid: _cuid), line(1, 1, uid: _cuid)],
          [_auth(0, 'A', failed: 4)],
        )(files);
      };
      await _round(wizard);

      wizard.useKey(0, MfcKeyType.a, keyHex(1));
      device.onStop = null;
      await wizard.startRound();

      final uploaded = MfcDump.parse(device.files[wizard.dumpPath]!);
      expect(uploaded.blocks[4], List.filled(16, 0x44));
      expect(uploaded.keyOf(0, MfcKeyType.a), keyHex(1));
      expect(device.files.containsKey(shadowPath), isFalse);
    },
  );

  group('fails, and says why, when', () {
    test('the firmware wrote no summary', () async {
      final device = FakeDevice()..files[pathReaderAuthLog] = 'End\n';
      final wizard = _wizard(device);

      await wizard.startRound();
      expect(
        device.files.containsKey(pathReaderAuthLog),
        isFalse,
        reason: 'a summary from an earlier emulation is not this round',
      );
      await wizard.finishRound();

      expect(
        (wizard.state as WizardFailed).error,
        ReaderKeyWizardError.noAuthSummary,
      );
    });

    test('the summary was cut short', () async {
      final device = FakeDevice()
        ..onStop = (files) => files[pathReaderAuthLog] = '${_auth(0, 'A')}\n';
      final wizard = _wizard(device);

      await wizard.startRound();
      await wizard.finishRound();

      expect(
        (wizard.state as WizardFailed).error,
        ReaderKeyWizardError.authSummaryCutShort,
      );
    });

    test('the Flipper does not emulate', () async {
      final wizard = _wizard(FakeDevice()..refuseEmulation = true);

      await wizard.startRound();

      expect(
        (wizard.state as WizardFailed).error,
        ReaderKeyWizardError.emulate,
      );
    });

    test('the SD card cannot be written', () async {
      final wizard = _wizard(FakeDevice()..failWrites = true);

      await wizard.startRound();

      expect(
        (wizard.state as WizardFailed).error,
        ReaderKeyWizardError.storage,
      );
    });
  });

  test('saving never overwrites a file', () async {
    final device = FakeDevice()..files['/ext/nfc/door.nfc'] = 'mine';
    final wizard = _wizard(device);

    expect(await wizard.save('/ext/nfc/door.nfc'), isFalse);
    expect(device.files['/ext/nfc/door.nfc'], 'mine');
    expect(await wizard.save('/ext/nfc/door2.nfc'), isTrue);
    expect(device.files['/ext/nfc/door2.nfc'], wizard.dump.render());
  });

  test('leaving mid-round stops the emulation', () async {
    final device = FakeDevice();
    final wizard = ReaderKeyWizard(
      device: device,
      uid: _uid,
      recoverer: FakeReaderCrack(),
      filterOver: FakeReaderKeys.new,
    );
    await wizard.startRound();

    wizard.dispose();
    await Future<void>.delayed(Duration.zero);

    expect(device.stops, 1);
  });

  test("the card's cuid is the firmware's", () {
    expect(MfcDump.blank(uid: const [1, 2, 3, 4]).cuid, 0x01020304);
    expect(MfcDump.blank(uid: const [0x91, 2, 3, 4]).cuid, 0x91020304);
    expect(
      MfcDump.blank(uid: const [0x04, 0xA1, 0xB2, 0xF3, 0xC4, 0xD5, 0xE6]).cuid,
      0xF3C4D5E6,
    );
  });
}
