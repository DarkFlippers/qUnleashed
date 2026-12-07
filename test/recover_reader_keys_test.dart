import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/mifare/known_key_filter.dart';
import 'package:qunleashed/pages/tools/mifare/mfkey32_api.dart';
import 'package:qunleashed/pages/tools/mifare/mfkey32_models.dart';
import 'package:qunleashed/pages/tools/mifare/mfkey32_recoverer.dart';
import 'package:qunleashed/pages/tools/mifare/recover_controller.dart';
import 'package:qunleashed/pages/tools/mifare/recover_models.dart';
import 'package:qunleashed/services/storage/key_dict_storage.dart';

import 'recover_controller_test.dart'
    show FakeReaderApi, FakeTagApi, FakeUploadClient;

/// Every key a reader used against an emulated card, and only once each.
///
/// The lines of one sector key in `.mfkey32.log` are not copies of each other.
/// Every authentication draws a fresh nonce, a reader may try several keys on
/// one sector, and the firmware pairs two consecutive attempts by sector and
/// key type rather than by key - so one line can hold halves of two keys and
/// crack to nothing. The log is only ever appended to, so lines from readers
/// met weeks apart sit side by side under the same card UID.
///
/// Keeping the first line per sector key, as the run used to, lost a key in
/// each of those three ways and reported success anyway.
///
/// The fakes below model a line the way the crypto behaves: each half of a
/// line is opened by one key, carried here in its `nr` field, and a line cracks
/// only when both halves were made with the same key.
void main() {
  group('a reader that used more than one key on a sector', () {
    test('has both keys kept', () async {
      final run = await recover([line(1, 1), line(2, 2)]);

      expect(run.keysOn('0', 'a'), [keyHex(1), keyHex(2)]);
      expect(run.saved, containsAll([keyHex(1), keyHex(2)]));
    });

    test('has each key reported once, however many lines it is on', () async {
      final run = await recover([
        line(1, 1),
        line(2, 2),
        line(1, 1),
        line(2, 2),
      ]);

      expect(run.keysOn('0', 'a'), [keyHex(1), keyHex(2)]);
    });
  });

  group('a mixed line', () {
    test('does not hide a clean line after it', () async {
      final run = await recover([line(1, 2), line(1, 1)]);

      expect(run.rowsOn('0', 'a').map((e) => e.key), [keyHex(1)]);
    });

    test('adds no row of its own beside a key that was found', () async {
      final run = await recover([line(1, 2), line(3, 3), line(2, 1)]);

      expect(
        run.rowsOn('0', 'a').where((e) => e.key == null),
        isEmpty,
        reason: 'the sector has a key, so it must not also read as not found',
      );
    });

    test('leaves one row for a sector where every line failed', () async {
      final run = await recover([line(1, 2), line(2, 3), line(3, 1)]);

      final rows = run.rowsOn('0', 'a');
      expect(rows, hasLength(1));
      expect(rows.single.key, isNull);
    });

    // Either half opened by a key already in hand means the line is that key or
    // a mix of it and another - and a mix cannot crack. Attacking it anyway is
    // the one part of a multi-key sector that costs time and finds nothing.
    test('is not attacked when either half is a key already found', () async {
      final run = await recover([line(1, 1), line(2, 1), line(1, 3)]);

      expect(run.reader.attacked, 1);
    });
  });

  group('lines from two readers under one card UID', () {
    // Extract MFC Keys on a saved card reuses that card's UID, so reader A's
    // old lines come first for the same sector key as reader B's new ones.
    test('keep the newer reader key', () async {
      final run = await recover([
        line(1, 1),
        line(1, 1),
        line(2, 2),
        line(2, 2),
      ]);

      expect(run.keysOn('0', 'a'), [keyHex(1), keyHex(2)]);
      expect(run.saved, containsAll([keyHex(1), keyHex(2)]));
    });

    test('attack only the lines no key in hand opens', () async {
      final run = await recover([
        line(1, 1),
        line(1, 1),
        line(2, 2),
        line(2, 2),
      ]);

      expect(
        run.reader.attacked,
        2,
        reason: 'one attack per key, not per line',
      );
    });

    test('a key already in the dictionary is not attacked at all', () async {
      final run = await recover([
        line(1, 1),
        line(1, 1),
        line(2, 2),
      ], dictionary: '${keyHex(1)}\n');

      expect(run.reader.attacked, 1);
      expect(run.controller.entries.map((e) => (e.key, e.isNew)), [
        (keyHex(1), false),
        (keyHex(2), true),
      ]);
      expect(
        (run.controller.state as RecoverSaved).skippedKnown,
        1,
        reason: 'one sector key was skipped, though three lines held it',
      );
    });
  });

  test('an exact repeat of a line is attacked once', () async {
    final repeated = line(1, 2);
    final run = await recover([repeated, repeated]);

    expect(run.reader.attacked, 1);
    expect(run.controller.totalUnits, 1);
  });

  test('every line is a unit, and every unit is finished', () async {
    final repeated = line(1, 1);
    final run = await recover([
      repeated,
      repeated,
      line(2, 2),
      line(1, 2),
      line(3, 4, sector: 1),
    ]);

    expect(run.controller.totalUnits, 4);
    expect(run.controller.doneUnits, 4);
  });

  test('sectors and key types are kept apart', () async {
    final run = await recover([
      line(1, 1),
      line(1, 1, keyType: 'B'),
      line(1, 1, sector: 1),
    ]);

    expect(run.keysOn('0', 'a'), [keyHex(1)]);
    expect(run.keysOn('0', 'b'), [keyHex(1)]);
    expect(run.keysOn('1', 'a'), [keyHex(1)]);
    expect(
      run.reader.attacked,
      3,
      reason: 'a key found on one sector key is not assumed for another',
    );
  });

  test('every filter built over the keys found is released', () async {
    final run = await recover([line(1, 1), line(2, 2), line(3, 3, sector: 1)]);

    // The first filter is the run's dictionary one, held until the page goes.
    expect(run.filters.skip(1).where((f) => !f.disposed), isEmpty);
  });

  // The filter over keys found only saves time. A throw out of it would reach
  // the run's own catch, which ends the run before the dictionary write - so
  // nothing found until then would be saved, for the sake of an optimisation.
  test('a filter that cannot be built costs time, not keys', () async {
    final run = await recover([
      line(1, 1),
      line(1, 1),
      line(2, 2),
    ], foundKeysFilterFails: true);

    expect(run.keysOn('0', 'a'), [keyHex(1), keyHex(2)]);
    expect(run.saved, containsAll([keyHex(1), keyHex(2)]));
    expect(run.reader.attacked, 3, reason: 'every line is attacked instead');
  });

  test('a Stop part way through a sector does not call it not found', () async {
    late final RecoverController controller;
    final run = await recover(
      [line(1, 2), line(2, 3), line(3, 3)],
      onAttack: () => controller.stop(),
      wire: (c) => controller = c,
    );

    expect(run.reader.attacked, 1);
    expect(run.controller.entries, isEmpty);
    expect((run.controller.state as RecoverSaved).stopped, isTrue);
  });
}

/// A distinct number for every line built, so no two are exact repeats unless
/// a test reuses one on purpose - the way a real reader draws a fresh nonce for
/// every authentication.
var _nonce = 0;

/// One `.mfkey32.log` line whose first half was made with key [first] and
/// second half with key [second].
String line(int first, int second, {int sector = 0, String keyType = 'A'}) {
  String hex(int value) => value.toRadixString(16).padLeft(8, '0');
  final n = ++_nonce;
  return 'Sec $sector key $keyType cuid 11111111 '
      'nt0 ${hex(0x10000 + n)} nr0 ${hex(first)} ar0 ${hex(0x20000 + n)} '
      'nt1 ${hex(0x30000 + n)} nr1 ${hex(second)} ar1 ${hex(0x40000 + n)}';
}

BigInt keyOf(int id) => BigInt.from(0xA0A1A2A30000 + id);
String keyHex(int id) => formatMifareKey(keyOf(id).toInt());

/// Cracks a line only when both halves carry the same key, as mfkey32 does.
class FakeReaderCrack implements MfKey32Recoverer {
  FakeReaderCrack({this.onAttack});

  final void Function()? onAttack;
  int attacked = 0;

  @override
  Future<BigInt?> bruteforceKey(MfKey32Nonce nonce) async {
    attacked++;
    onAttack?.call();
    return nonce.nr0 == nonce.nr1 ? keyOf(nonce.nr0) : null;
  }
}

/// Opens a half whose key is among the keys it was built over, the way the
/// native trial does - one crypto1 pass per key, against one half at a time.
class FakeReaderKeys implements KnownKeyFilter {
  FakeReaderKeys(Iterable<String> keys) : keys = keys.toSet();

  final Set<String> keys;
  bool disposed = false;

  @override
  BigInt? readerMatch({
    required int uid,
    required int nt,
    required int nr,
    required int ar,
  }) => keys.contains(formatMifareKey(keyOf(nr).toInt())) ? keyOf(nr) : null;

  @override
  BigInt? nestedMatch({required int cuid, required int nt, required int ks}) =>
      null;

  @override
  void dispose() => disposed = true;
}

typedef ReaderRun = ({
  RecoverController controller,
  FakeReaderCrack reader,
  List<FakeReaderKeys> filters,
});

Future<ReaderRun> recover(
  List<String> lines, {
  String dictionary = '',
  void Function()? onAttack,
  void Function(RecoverController controller)? wire,
  bool foundKeysFilterFails = false,
}) async {
  final client = FakeUploadClient(
    '',
    byPath: {
      pathNonceLog: '${lines.join('\n')}\n',
      mfClassicKeyDict.user: dictionary,
    },
  );
  final reader = FakeReaderCrack(onAttack: onAttack);
  final filters = <FakeReaderKeys>[];
  final controller = RecoverController(
    client: client,
    mfApi: FakeReaderApi(exists: true),
    nestedApi: FakeTagApi(),
    mfRecoverer: reader,
    knownKeyFilter: (keys) {
      // The first filter a run builds is over its dictionaries; every later
      // one is over the keys a sector key has yielded.
      if (foundKeysFilterFails && filters.isNotEmpty) {
        throw StateError('the engine is not in this build');
      }
      final filter = FakeReaderKeys(keys);
      filters.add(filter);
      return filter;
    },
  );
  addTearDown(controller.dispose);
  wire?.call(controller);

  await controller.start();

  expect(controller.state, isA<RecoverSaved>());
  return (controller: controller, reader: reader, filters: filters);
}

extension on ReaderRun {
  List<RecoverEntry> rowsOn(String sector, String keyType) => controller.entries
      .where((e) => e.sectorName == sector && e.keyName == keyType)
      .toList();

  List<String?> keysOn(String sector, String keyType) =>
      rowsOn(sector, keyType).map((e) => e.key).toList();

  List<String> get saved => (controller.state as RecoverSaved).keys;
}
