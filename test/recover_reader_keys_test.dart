import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/mifare/known_key_filter.dart';
import 'package:qunleashed/pages/tools/mifare/mfkey32_api.dart';
import 'package:qunleashed/pages/tools/mifare/mfkey32_models.dart';
import 'package:qunleashed/pages/tools/mifare/mfkey32_recoverer.dart';
import 'package:qunleashed/pages/tools/mifare/recover_controller.dart';
import 'package:qunleashed/pages/tools/mifare/recover_models.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/storage/key_dict_storage.dart';

import 'recover_controller_test.dart'
    show FakeReaderApi, FakeTagApi, FakeUploadClient;

/// Every key recoverable from the lines a reader left, and each only once.
///
/// The lines of one sector key in `.mfkey32.log` are not copies of each other.
/// Every authentication carries a fresh nonce, a reader may try several keys
/// on one sector, and the firmware pairs two consecutive attempts by sector
/// and key type rather than by key - so one line can hold halves of two keys
/// and crack to nothing. The log is only ever appended to, so lines from
/// readers met weeks apart sit side by side under the same card UID.
///
/// Keeping the first line per sector key, as the run used to, lost a key in
/// each of those three ways, and nothing said a line had gone unexamined.
///
/// The fakes below model a line the way the crypto behaves: each half of a
/// line is one authentication made with one key, and a line cracks only when
/// both halves were made with the same key. The key is carried in a half's
/// `nr`, and its `ar` is tied to the card, the nonce and the key, so a check
/// handed the wrong field of the right half answers nothing.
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
      expect(rows.single.note, isNull);
    });

    // Either half opened by a key already in hand means the line is that key or
    // a mix of it and another - and a mix cannot crack. Attacking it anyway is
    // the one avoidable cost of a multi-key sector.
    test('is not attacked when either half is a key already found', () async {
      final run = await recover([line(1, 1), line(2, 1), line(1, 3)]);

      expect(run.reader.attacked, 1);
    });

    test('gives up a dictionary key from either half', () async {
      final dictionary = '${keyHex(1)}\n';
      final first = await recover([line(1, 2)], dictionary: dictionary);
      final second = await recover([line(2, 1)], dictionary: dictionary);

      for (final run in [first, second]) {
        expect(run.reader.attacked, 0);
        expect(run.controller.entries.map((e) => (e.key, e.isNew)), [
          (keyHex(1), false),
        ]);
      }
    });

    // Each half is checked on its own, so a known key sharing a line with a
    // key already found is still seen - whichever line came first.
    test('reports the same keys whichever order its lines come in', () async {
      final dictionary = '${keyHex(1)}\n';
      final forward = await recover([
        line(1, 2),
        line(2, 2),
      ], dictionary: dictionary);
      final backward = await recover([
        line(2, 2),
        line(1, 2),
      ], dictionary: dictionary);

      expect(forward.keysOn('0', 'a'), unorderedEquals([keyHex(1), keyHex(2)]));
      expect(
        backward.keysOn('0', 'a'),
        unorderedEquals([keyHex(1), keyHex(2)]),
      );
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

    test('a key already in the dictionary is not attacked again', () async {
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
        run.controller.doneUnits,
        run.controller.totalUnits,
        reason: 'a line the dictionary answered is still a finished line',
      );
    });
  });

  // The footnote says "N sector keys were already in your dictionary and were
  // not attacked again" - so it counts sector keys, and only untouched ones.
  group('the already-known count', () {
    test('counts a sector key once, however many keys it held', () async {
      final run = await recover([
        line(1, 1),
        line(2, 2),
        line(1, 1),
      ], dictionary: '${keyHex(1)}\n${keyHex(2)}\n');

      expect(run.reader.attacked, 0);
      expect(run.skippedKnown, 1);
    });

    test('counts each sector key on its own', () async {
      final run = await recover([
        line(1, 1),
        line(1, 1, sector: 1),
      ], dictionary: '${keyHex(1)}\n');

      expect(run.skippedKnown, 2);
    });

    test('leaves out a sector key that was attacked as well', () async {
      final run = await recover([
        line(1, 1),
        line(2, 2),
      ], dictionary: '${keyHex(1)}\n');

      expect(run.reader.attacked, 1);
      expect(run.skippedKnown, 0);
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

  test('cards, sectors and key types are kept apart', () async {
    final run = await recover([
      line(1, 1),
      line(1, 1, keyType: 'B'),
      line(1, 1, sector: 1),
      line(2, 2, uid: 0x22222222),
    ]);

    expect(run.keysOn('0', 'a'), [keyHex(1), keyHex(2)]);
    expect(run.keysOn('0', 'b'), [keyHex(1)]);
    expect(run.keysOn('1', 'a'), [keyHex(1)]);
    expect(
      run.controller.entries.where((e) => e.key == keyHex(2)).single.cuid,
      0x22222222,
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

  group('a Stop part way through a sector', () {
    test('says it was stopped, not that nothing was found', () async {
      late final RecoverController controller;
      final run = await recover(
        [line(1, 2), line(2, 3), line(3, 3)],
        onAttack: () => controller.stop(),
        withController: (c) => controller = c,
      );

      expect(run.reader.attacked, 1);
      final row = run.rowsOn('0', 'a').single;
      expect(row.key, isNull);
      expect(row.note, l10n.mfHardnestedStopped);
      expect(run.stopped, isTrue);
    });

    test('keeps a key it already had, and says nothing more', () async {
      late final RecoverController controller;
      final run = await recover(
        [line(1, 1), line(2, 3), line(3, 3)],
        onAttack: () => controller.stop(),
        withController: (c) => controller = c,
      );

      expect(run.reader.attacked, 1);
      expect(run.rowsOn('0', 'a').map((e) => (e.key, e.note)), [
        (keyHex(1), null),
      ]);
      expect(run.saved, [keyHex(1)]);
    });

    // The "stopped" row is for the sector that was being worked on. One the
    // run never reached was not stopped, it was not started - and a row for
    // every such sector would bury the one that matters.
    test('leaves the sectors it never reached off the summary', () async {
      late final RecoverController controller;
      final run = await recover(
        [line(1, 2), line(1, 1, sector: 1), line(1, 1, sector: 2)],
        onAttack: () => controller.stop(),
        withController: (c) => controller = c,
      );

      expect(run.controller.entries.map((e) => (e.sectorName, e.key)), [
        ('0', null),
      ]);
    });
  });

  // Backing out of the page abandons the run: the dictionary write is a
  // read-modify-write over a client the page no longer owns.
  test('a page closed part way through a sector writes nothing', () async {
    late final RecoverController controller;
    final parts = buildRun(
      [line(1, 1), line(2, 3), line(3, 3)],
      onAttack: (attacked) {
        if (attacked == 2) controller.dispose();
      },
    );
    controller = parts.controller;

    await controller.start();

    expect(parts.reader.attacked, 2, reason: 'no line after the page went');
    expect(parts.client.framesSent, 0, reason: 'and no dictionary write');
    expect(parts.filters.where((f) => !f.disposed), isEmpty);
  });
}

/// A distinct number for every line built, so no two are exact repeats unless
/// a test reuses one on purpose - the way every real authentication carries a
/// fresh nonce.
var _nonce = 0;

/// The `ar` a half made with key [id] carries, tied to the card and the nonce
/// as the real one is through the cipher.
int _ar(int uid, int nt, int id) => (uid ^ nt ^ (id * 0x9E3779B1)) & 0xFFFFFFFF;

/// Whether a half was made with key [id].
bool _madeWith(int uid, int nt, int nr, int ar, int id) =>
    nr == id && ar == _ar(uid, nt, id);

/// One `.mfkey32.log` line whose first half was made with key [first] and
/// second half with key [second].
String line(
  int first,
  int second, {
  int sector = 0,
  String keyType = 'A',
  int uid = 0x11111111,
}) {
  String hex(int value) => value.toRadixString(16).padLeft(8, '0');
  final n = ++_nonce;
  final nt0 = 0x10000 + n;
  final nt1 = 0x30000 + n;
  return 'Sec $sector key $keyType cuid ${hex(uid)} '
      'nt0 ${hex(nt0)} nr0 ${hex(first)} ar0 ${hex(_ar(uid, nt0, first))} '
      'nt1 ${hex(nt1)} nr1 ${hex(second)} ar1 ${hex(_ar(uid, nt1, second))}';
}

BigInt keyOf(int id) => BigInt.from(0xA0A1A2A30000 + id);
String keyHex(int id) => formatMifareKey(keyOf(id).toInt());

/// Cracks a line only when both halves were made with the same key, as
/// mfkey32 does.
class FakeReaderCrack implements MfKey32Recoverer {
  FakeReaderCrack({this.onAttack});

  final void Function(int attacked)? onAttack;
  int attacked = 0;

  @override
  Future<BigInt?> bruteforceKey(MfKey32Nonce n) async {
    // Counted on its own line: as the argument of `?.call` it would not be
    // evaluated at all whenever onAttack is null.
    attacked++;
    onAttack?.call(attacked);
    final id = n.nr0;
    final clean =
        _madeWith(n.uid, n.nt0, n.nr0, n.ar0, id) &&
        _madeWith(n.uid, n.nt1, n.nr1, n.ar1, id);
    return clean ? keyOf(id) : null;
  }
}

/// Opens a half made with one of the keys it was built over, the way the
/// native trial does - one pass per key, against one half at a time - and
/// answers nothing once disposed, as the native one does.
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
  }) {
    if (disposed) return null;
    final known = keys.contains(keyHex(nr)) && _madeWith(uid, nt, nr, ar, nr);
    return known ? keyOf(nr) : null;
  }

  @override
  BigInt? nestedMatch({required int cuid, required int nt, required int ks}) =>
      null;

  @override
  void dispose() => disposed = true;
}

typedef ReaderParts = ({
  RecoverController controller,
  FakeUploadClient client,
  FakeReaderCrack reader,
  List<FakeReaderKeys> filters,
});

/// A controller over a reader log of [lines], not yet started.
ReaderParts buildRun(
  List<String> lines, {
  String dictionary = '',
  void Function(int attacked)? onAttack,
  bool foundKeysFilterFails = false,
}) {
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
  return (
    controller: controller,
    client: client,
    reader: reader,
    filters: filters,
  );
}

/// Runs [lines] to the end, with the page kept open throughout.
Future<ReaderParts> recover(
  List<String> lines, {
  String dictionary = '',
  void Function()? onAttack,
  void Function(RecoverController controller)? withController,
  bool foundKeysFilterFails = false,
}) async {
  final parts = buildRun(
    lines,
    dictionary: dictionary,
    onAttack: onAttack == null ? null : (_) => onAttack(),
    foundKeysFilterFails: foundKeysFilterFails,
  );
  addTearDown(parts.controller.dispose);
  withController?.call(parts.controller);

  await parts.controller.start();

  expect(parts.controller.state, isA<RecoverSaved>());
  return parts;
}

extension on ReaderParts {
  List<RecoverEntry> rowsOn(String sector, String keyType) => controller.entries
      .where((e) => e.sectorName == sector && e.keyName == keyType)
      .toList();

  List<String?> keysOn(String sector, String keyType) =>
      rowsOn(sector, keyType).map((e) => e.key).toList();

  RecoverSaved get _saved => controller.state as RecoverSaved;
  List<String> get saved => _saved.keys;
  int get skippedKnown => _saved.skippedKnown;
  bool get stopped => _saved.stopped;
}
