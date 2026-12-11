// The reader-key wizard's rounds, against a Flipper that answers the way the
// Unleashed firmware does when an emulation stops: nonce lines appended to
// `.mfkey32.log`, the auth summary rewritten, and a `.shd` saved when the
// reader wrote to the card.
//
// What goes wrong quietly here: lines from earlier sessions cracked as this
// round's, a stale `.shd` emulated in place of the re-keyed dump, what the
// reader wrote lost to a round that did not finish, a summary left from
// another emulation read as this one, and a key the reader refused offered
// first again.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/mifare/mfc_dump.dart';
import 'package:qunleashed/pages/tools/mifare/mfkey32_api.dart';
import 'package:qunleashed/pages/tools/mifare/reader_auth_log.dart';
import 'package:qunleashed/pages/tools/mifare/reader_key_wizard.dart';
import 'package:qunleashed/services/emulate/service.dart' show EmulateError;
import 'package:qunleashed/services/native.dart';

import 'recover_reader_keys_test.dart'
    show FakeReaderCrack, FakeReaderKeys, keyHex, line;

const _uid = [0x11, 0x11, 0x11, 0x11];
const _cuid = 0x11111111;

/// A summary line as the firmware writes it, `%08lx` for the cuid.
String authLine(
  int sector,
  String key, {
  int ok = 0,
  int failed = 0,
  int nested = 0,
  int cuid = _cuid,
}) =>
    'Sec $sector key $key cuid ${cuid.toRadixString(16).padLeft(8, '0')} '
    'ok $ok failed $failed nested_failed $nested';

const _auth = authLine;

class FakeDevice implements ReaderKeyDevice {
  final files = <String, String>{};

  /// What the firmware does as emulation stops: given the files, change them.
  void Function(Map<String, String> files)? onStop;

  String? emulating;

  /// Why the Flipper will not emulate, when set.
  EmulateError? refuse;
  bool failWrites = false;

  /// The firmware saves, and its answer to the exit is lost.
  bool stopUnanswered = false;
  Object? stopThrows;

  /// Paths whose next read fails, once each: a link that blips.
  final failReadOnce = <String>{};

  final reads = <String>[];

  /// Held until completed, when set: a slow link.
  Completer<void>? holdWrite;
  Completer<void>? holdStart;

  int writes = 0;
  int starts = 0;
  int stops = 0;

  @override
  Future<List<int>?> read(String path) async {
    reads.add(path);
    if (failReadOnce.remove(path)) throw StateError('link dropped');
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
    writes++;
    await holdWrite?.future;
    if (failWrites) throw StateError('SD card removed');
    files[path] = text;
  }

  @override
  Future<void> delete(String path) async => files.remove(path);

  @override
  Future<EmulateError?> startEmulation(String path) async {
    starts++;
    await holdStart?.future;
    if (refuse == null) emulating = path;
    return refuse;
  }

  @override
  Future<bool> stopEmulation() async {
    stops++;
    emulating = null;
    onStop?.call(files);
    if (stopThrows case final thrown?) throw thrown;
    return !stopUnanswered;
  }
}

/// The firmware's part of a round in which the reader made [lines] and its
/// auths ended as [auths].
void Function(Map<String, String>) readerRound(
  List<String> lines,
  List<String> auths,
) => (files) {
  files[pathNonceLog] =
      '${files[pathNonceLog] ?? ''}${lines.map((l) => '$l\n').join()}';
  files[pathReaderAuthLog] = '${[...auths, 'End'].join('\n')}\n';
};

const _reader = readerRound;

ReaderKeyWizard _wizard(FakeDevice device, {FakeReaderCrack? recoverer}) {
  final wizard = ReaderKeyWizard(
    device: device,
    uid: _uid,
    recoverer: recoverer ?? FakeReaderCrack(),
    filterOver: FakeReaderKeys.new,
  );
  addTearDown(wizard.dispose);
  return wizard;
}

/// The firmware's part of a round in which the reader wrote [key] to
/// [sector]'s key A, then made [lines] and its auths ended as [auths].
void Function(Map<String, String>) _readerWriting(
  ReaderKeyWizard wizard,
  int sector,
  String key,
  List<String> lines,
  List<String> auths,
) => (files) {
  files[_shadowOf(wizard)] = MfcDump.parse(files[wizard.dumpPath]!)
      .withKey(sector, MfcKeyType.a, key)
      .render();
  _reader(lines, auths)(files);
};

String _shadowOf(ReaderKeyWizard wizard) =>
    wizard.dumpPath.replaceFirst('.nfc', '.shd');

ReaderKeyWizardError? _error(ReaderKeyWizard wizard) => switch (wizard.state) {
  WizardFailed(:final error) => error,
  _ => null,
};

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
    'a key the reader takes reads as opened, one it refuses goes last',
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
      expect(second.single.candidates, [keyHex(2), keyHex(1)]);

      wizard.useKey(0, MfcKeyType.a, keyHex(2));
      device.onStop = _reader([], [_auth(0, 'A', ok: 1)]);
      final third = await _round(wizard);
      expect(third.single.opened, isTrue);
      expect(third.single.dumpKey, keyHex(2));
    },
  );

  test('a key the reader wrote is flagged as its own, that round', () async {
    final device = FakeDevice();
    final wizard = _wizard(device);
    device.onStop = _readerWriting(wizard, 1, 'A1A2A3A4A5A6', [], [
      _auth(0, 'A', ok: 1),
      _auth(1, 'A', ok: 2),
    ]);

    final slots = await _round(wizard);

    expect(slots.map((s) => s.readerWroteKey), [false, true]);
    expect(slots.last.dumpKey, 'A1A2A3A4A5A6');

    device.onStop = _reader([], [_auth(1, 'A', ok: 1)]);
    final next = await _round(wizard);
    expect(next.single.readerWroteKey, isFalse);
    expect(next.single.dumpKey, 'A1A2A3A4A5A6');
  });

  test(
    "a slot the reader wrote holds no refusal against the dump's key",
    () async {
      final device = FakeDevice()
        ..onStop = _reader(
          [line(1, 2, uid: _cuid), line(1, 2, uid: _cuid)],
          [_auth(0, 'A', failed: 4)],
        );
      final wizard = _wizard(device);
      await _round(wizard);

      wizard.useKey(0, MfcKeyType.a, keyHex(2));
      device.onStop = _readerWriting(wizard, 0, keyHex(1), [], [
        _auth(0, 'A', failed: 1),
      ]);
      final slots = await _round(wizard);

      expect(slots.single.readerWroteKey, isTrue);
      expect(slots.single.dumpKey, keyHex(1));
      expect(slots.single.candidates, [keyHex(1), keyHex(2)]);

      device.onStop = null;
      await wizard.startRound();
      expect(
        MfcDump.parse(device.files[wizard.dumpPath]!).keyOf(0, MfcKeyType.a),
        keyHex(1),
        reason: 'the key picked before the reader wrote is not laid over it',
      );
    },
  );

  test('a key that opened is not demoted by a failure beside it', () async {
    final device = FakeDevice()
      ..onStop = _reader(
        [line(1, 2, uid: _cuid), line(1, 2, uid: _cuid)],
        [_auth(0, 'A', failed: 4)],
      );
    final wizard = _wizard(device);
    await _round(wizard);

    wizard.useKey(0, MfcKeyType.a, keyHex(1));
    device.onStop = _reader([], [_auth(0, 'A', ok: 1, failed: 1)]);
    final slots = await _round(wizard);

    expect(slots.single.opened, isTrue);
    expect(slots.single.candidates, [keyHex(1), keyHex(2)]);
  });

  test('a sector reached only nested is offered the keys of others, each '
      'until it refuses it', () async {
    final device = FakeDevice()
      ..onStop = _reader(
        [line(1, 2, uid: _cuid), line(1, 2, uid: _cuid)],
        [_auth(0, 'A', failed: 2)],
      );
    final wizard = _wizard(device);
    await _round(wizard);

    wizard.useKey(0, MfcKeyType.a, keyHex(1));
    device.onStop = _reader([], [
      _auth(0, 'A', ok: 1),
      _auth(14, 'B', nested: 2),
    ]);
    final second = await _round(wizard);
    expect(second.last.nestedOnly, isTrue);
    expect(second.last.otherKeys, [keyHex(1), keyHex(2)]);

    for (final (tried, left) in [
      (keyHex(1), [keyHex(2)]),
      (keyHex(2), <String>[]),
    ]) {
      wizard.useKey(14, MfcKeyType.b, tried);
      device.onStop = _reader([], [
        _auth(0, 'A', ok: 1),
        _auth(14, 'B', nested: 1),
      ]);
      final slots = await _round(wizard);
      expect(slots.last.otherKeys, left, reason: 'refused nested: $tried');
    }
  });

  test('a key put in by hand that opened is offered, but not to its own '
      'sector', () async {
    final device = FakeDevice()
      ..onStop = _reader([], [_auth(0, 'A', ok: 1), _auth(14, 'B', nested: 2)]);
    final wizard = _wizard(device)..useKey(0, MfcKeyType.a, keyHex(5));

    final slots = await _round(wizard);

    expect(slots.first.otherKeys, isEmpty);
    expect(slots.last.otherKeys, [keyHex(5)]);
  });

  test('keys found over rounds keep their order, once each', () async {
    final device = FakeDevice()
      ..onStop = _reader(
        [line(1, 2, uid: _cuid), line(1, 2, uid: _cuid)],
        [_auth(0, 'A', failed: 4)],
      );
    final wizard = _wizard(device);
    await _round(wizard);

    device.onStop = _reader(
      [line(2, 3, uid: _cuid), line(2, 3, uid: _cuid)],
      [_auth(0, 'A', failed: 4)],
    );
    final slots = await _round(wizard);

    expect(slots.single.candidates, [keyHex(1), keyHex(2), keyHex(3)]);
  });

  test('a failed crack marks its own sector key, key B too', () async {
    final device = FakeDevice()
      ..onStop = _reader(
        [
          line(1, 1, uid: _cuid),
          line(1, 1, uid: _cuid),
          line(3, 3, sector: 1, keyType: 'B', uid: _cuid),
          line(3, 3, sector: 1, keyType: 'B', uid: _cuid),
        ],
        [_auth(0, 'A', failed: 4), _auth(1, 'B', failed: 4)],
      );
    final crack = FakeReaderCrack(
      onAttack: (n) => n == 1 ? throw StateError('engine crashed') : null,
    );

    final slots = await _round(_wizard(device, recoverer: crack));

    expect(slots.map((s) => (s.sector, s.keyType, s.crackFailed)), [
      (0, MfcKeyType.a, true),
      (1, MfcKeyType.b, false),
    ]);
    expect(slots.last.candidates, [keyHex(3)]);
    expect(slots.last.dumpKey, 'FFFFFFFFFFFF');
  });

  test('a sector past the card has no key to show', () async {
    final device = FakeDevice()
      ..onStop = _reader([], [_auth(20, 'A', failed: 1)]);

    final slots = await _round(_wizard(device));

    expect(slots.single.dumpKey, isNull);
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

  test("a summary of only another card's lines is said, not taken for no "
      'reader', () async {
    const other =
        'Sec 0 key A cuid 22222222 ok 1 failed 0 nested_failed 0\nEnd\n';
    final device = FakeDevice()
      ..onStop = (files) => files[pathReaderAuthLog] = other;
    final wizard = _wizard(device);

    await wizard.startRound();
    await wizard.finishRound();

    expect(_error(wizard), ReaderKeyWizardError.authSummaryUnreadable);
    expect(parseReaderAuthLog(other, cuid: _cuid)?.skipped, 1);
  });

  test('a round with no reader is empty', () async {
    final device = FakeDevice()..onStop = _reader([], []);

    expect(await _round(_wizard(device)), isEmpty);
  });

  test('a count past an int skips its line', () {
    final parsed = parseReaderAuthLog(
      '${_auth(0, 'A', ok: 1)}\n'
      'Sec 1 key A cuid 11111111 ok 99999999999999999999 failed 0 '
      'nested_failed 0\nEnd\n',
      cuid: _cuid,
    );

    expect(parsed?.auths.map((a) => a.sector), [0]);
    expect(parsed?.skipped, 1);
  });

  test('a 7-byte card is matched by the cuid the firmware prints', () async {
    const uid = [0x04, 0xA1, 0xB2, 0xF3, 0xC4, 0xD5, 0xE6];
    const cuid = 0xF3C4D5E6;
    final device = FakeDevice()
      ..onStop = _reader(
        [line(1, 1, uid: cuid), line(1, 1, uid: cuid)],
        [_auth(0, 'A', failed: 2, cuid: cuid)],
      );
    final wizard = ReaderKeyWizard(
      device: device,
      uid: uid,
      recoverer: FakeReaderCrack(),
      filterOver: FakeReaderKeys.new,
    );
    addTearDown(wizard.dispose);

    final slots = await _round(wizard);

    expect(wizard.dumpPath, endsWith('/04A1B2F3C4D5E6.nfc'));
    expect(slots.single.candidates, [keyHex(1)]);
  });

  test('a round every auth passed reads no nonce log', () async {
    final device = FakeDevice()..onStop = _reader([], [_auth(0, 'A', ok: 1)]);

    await _round(_wizard(device));

    expect(device.reads, isNot(contains(pathNonceLog)));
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

  group('a round the Flipper vouched for', () {
    test('is read again on retry, not emulated again', () async {
      final device = FakeDevice()
        ..onStop = _reader(
          [line(1, 1, uid: _cuid), line(1, 1, uid: _cuid)],
          [_auth(0, 'A', failed: 4)],
        )
        ..failReadOnce.add(pathNonceLog);
      final wizard = _wizard(device);
      await wizard.startRound();
      await wizard.finishRound();
      expect(_error(wizard), ReaderKeyWizardError.storage);

      wizard.useKey(0, MfcKeyType.a, keyHex(9));
      expect(
        wizard.dump.keyOf(0, MfcKeyType.a),
        'FFFFFFFFFFFF',
        reason: 'the round is judged against the dump it emulated',
      );
      await wizard.retry();

      final slots = (wizard.state as WizardRoundDone).slots;
      expect(slots.single.candidates, [keyHex(1)]);
      expect((device.starts, device.stops), (1, 1));
    });

    test('and read back short of whole keeps what the reader wrote', () async {
      final device = FakeDevice();
      final wizard = _wizard(device);
      device.onStop = (files) {
        _readerWriting(wizard, 1, keyHex(7), [], [])(files);
        files[pathReaderAuthLog] = '${_auth(1, 'A', ok: 1)}\n';
      };
      await wizard.startRound();
      await wizard.finishRound();
      expect(_error(wizard), ReaderKeyWizardError.authSummaryCutShort);

      device.onStop = null;
      await wizard.retry();

      expect(
        MfcDump.parse(device.files[wizard.dumpPath]!).keyOf(1, MfcKeyType.a),
        keyHex(7),
      );
    });
  });

  group('a round that did not finish', () {
    test('keeps what the reader wrote, under the key picked since', () async {
      final device = FakeDevice()..stopUnanswered = true;
      final wizard = _wizard(device);
      device.onStop = _readerWriting(wizard, 1, keyHex(7), [], []);

      await wizard.startRound();
      await wizard.finishRound();
      expect(_error(wizard), ReaderKeyWizardError.stopUnconfirmed);

      wizard.useKey(0, MfcKeyType.a, keyHex(1));
      device
        ..stopUnanswered = false
        ..onStop = null;
      await wizard.startRound();

      final uploaded = MfcDump.parse(device.files[wizard.dumpPath]!);
      expect(uploaded.keyOf(1, MfcKeyType.a), keyHex(7));
      expect(uploaded.keyOf(0, MfcKeyType.a), keyHex(1));
      expect(device.files.containsKey(_shadowOf(wizard)), isFalse);
    });

    test('a shadow that will not parse is kept and said', () async {
      final device = FakeDevice();
      final wizard = _wizard(device);
      device.onStop = (files) {
        files[_shadowOf(wizard)] = 'Filetype: Flipper NFC device\nVersion: 4';
        _reader([], [_auth(0, 'A', ok: 1)])(files);
      };

      await wizard.startRound();
      await wizard.finishRound();

      expect(_error(wizard), ReaderKeyWizardError.shadowUnreadable);
      expect(device.files.containsKey(_shadowOf(wizard)), isTrue);

      await wizard.startRound();
      expect(_error(wizard), ReaderKeyWizardError.shadowUnreadable);
      expect(device.files.containsKey(_shadowOf(wizard)), isTrue);
    });
  });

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
      final wizard = _wizard(
        FakeDevice()..refuse = EmulateError.appStartFailed,
      );

      await wizard.startRound();

      expect(_error(wizard), ReaderKeyWizardError.emulate);
    });

    test('another app is open on the Flipper', () async {
      final wizard = _wizard(FakeDevice()..refuse = EmulateError.busy);

      await wizard.startRound();

      expect(_error(wizard), ReaderKeyWizardError.busy);
    });

    test('the stop throws', () async {
      final wizard = _wizard(
        FakeDevice()..stopThrows = StateError('link gone'),
      );

      await wizard.startRound();
      await wizard.finishRound();

      expect(_error(wizard), ReaderKeyWizardError.stopUnconfirmed);
    });

    test('there is no engine to crack with', () async {
      final device = FakeDevice()
        ..onStop = _reader(
          [line(1, 1, uid: _cuid), line(1, 1, uid: _cuid)],
          [_auth(0, 'A', failed: 4)],
        );
      final crack = FakeReaderCrack(
        onAttack: (_) => throw const NativeEngineUnavailable('no library'),
      );
      final wizard = _wizard(device, recoverer: crack);

      await wizard.startRound();
      await wizard.finishRound();

      expect(_error(wizard), ReaderKeyWizardError.engineUnavailable);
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

  test('saving never overwrites a file, and says when it fails', () async {
    final device = FakeDevice()..files['/ext/nfc/door.nfc'] = 'mine';
    final wizard = _wizard(device);

    expect(await wizard.save('/ext/nfc/door.nfc'), ReaderKeySave.exists);
    expect(device.files['/ext/nfc/door.nfc'], 'mine');
    expect(await wizard.save('/ext/nfc/door2.nfc'), ReaderKeySave.saved);
    expect(device.files['/ext/nfc/door2.nfc'], wizard.dump.render());

    device.files['/ext/nfc/gate.shd'] = 'a reader wrote to the old gate';
    expect(
      await wizard.save('/ext/nfc/gate.nfc'),
      ReaderKeySave.exists,
      reason: 'the Flipper would load the shadow in its place',
    );

    device.failWrites = true;
    expect(await wizard.save('/ext/nfc/door3.nfc'), ReaderKeySave.failed);
  });

  group('leaving the page', () {
    ReaderKeyWizard undisposed(FakeDevice device) => ReaderKeyWizard(
      device: device,
      uid: _uid,
      recoverer: FakeReaderCrack(),
      filterOver: FakeReaderKeys.new,
    );

    test('mid-round stops the emulation', () async {
      final device = FakeDevice();
      final wizard = undisposed(device);
      await wizard.startRound();

      wizard.dispose();
      await Future<void>.delayed(Duration.zero);

      expect(device.stops, 1);
    });

    test('while the Flipper starts stops it once started', () async {
      final device = FakeDevice()..holdStart = Completer();
      final wizard = undisposed(device);
      final starting = wizard.startRound();
      await Future<void>.delayed(Duration.zero);
      expect(device.starts, 1);

      wizard.dispose();
      device.holdStart!.complete();
      await starting;

      expect(device.stops, 1);
    });

    test('during the upload never starts it', () async {
      final device = FakeDevice()..holdWrite = Completer();
      final wizard = undisposed(device);
      final starting = wizard.startRound();
      await Future<void>.delayed(Duration.zero);

      wizard.dispose();
      device.holdWrite!.complete();
      await starting;

      expect(device.starts, 0);
    });
  });

  test('a second tap while a round runs does nothing', () async {
    final device = FakeDevice()..onStop = _reader([], [_auth(0, 'A', ok: 1)]);
    final wizard = _wizard(device);

    await Future.wait([wizard.startRound(), wizard.startRound()]);
    expect((device.writes, device.starts), (1, 1));

    wizard.useKey(0, MfcKeyType.a, keyHex(1));
    expect(wizard.dump.keyOf(0, MfcKeyType.a), 'FFFFFFFFFFFF');

    await Future.wait([wizard.finishRound(), wizard.finishRound()]);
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
