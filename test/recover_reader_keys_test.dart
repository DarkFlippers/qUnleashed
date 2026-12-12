import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/mifare/known_key_filter.dart';
import 'package:qunleashed/pages/tools/mifare/mfkey32_api.dart';
import 'package:qunleashed/pages/tools/mifare/mfkey32_models.dart';
import 'package:qunleashed/pages/tools/mifare/mfkey32_recoverer.dart';
import 'package:qunleashed/pages/tools/mifare/recover_controller.dart';
import 'package:qunleashed/pages/tools/mifare/recover_models.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/logging.dart';
import 'package:qunleashed/services/native.dart';
import 'package:qunleashed/services/storage/key_dict_storage.dart';

import 'kept_lines.dart';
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
/// both halves were made with the same key. The key is carried in the low bits
/// of a half's `nr`, the rest of it differs per half, and its `ar` is tied to
/// the card, the nonce, the `nr` and the key - so a check handed a field of
/// the other half, or of nothing, answers nothing.
void main() {
  group('a reader that used more than one key on a sector', () {
    test('has both keys kept', () async {
      final run = await recover([line(1, 1), line(2, 2)]);

      expect(run.keysOn('0', 'A'), [keyHex(1), keyHex(2)]);
      expect(run.saved, containsAll([keyHex(1), keyHex(2)]));
    });

    test('has each key reported once, however many lines it is on', () async {
      final run = await recover([
        line(1, 1),
        line(2, 2),
        line(1, 1),
        line(2, 2),
      ]);

      expect(run.keysOn('0', 'A'), [keyHex(1), keyHex(2)]);
      expect(
        run.reader.attacked,
        2,
        reason: 'a key found earlier still answers once a later one is found',
      );
    });
  });

  group('a mixed line', () {
    test('does not hide a clean line after it', () async {
      final run = await recover([line(1, 2), line(1, 1)]);

      expect(run.rowsOn('0', 'A').map((e) => e.key), [keyHex(1)]);
    });

    test('adds no row of its own beside a key that was found', () async {
      final run = await recover([line(1, 2), line(3, 3), line(2, 1)]);

      expect(
        run.rowsOn('0', 'A').where((e) => e.key == null),
        isEmpty,
        reason: 'the sector has a key, so it must not also read as not found',
      );
    });

    // Every key used once, so no two attempts share one: nothing, on any
    // line or across them, can crack.
    test('leaves one row for a sector where every line failed', () async {
      final run = await recover([line(1, 2), line(3, 4), line(5, 6)]);

      final rows = run.rowsOn('0', 'A');
      expect(rows, hasLength(1));
      expect(rows.single.key, isNull);
      expect(rows.single.note, isNull);
    });

    // Either half opened by a key already in hand means the line is that key or
    // a mix of it and another - and a mix cannot crack. The half left over is
    // still cracked, against the attempts in reach after it that no key in hand
    // opens - so never the half beside it: that pair could only give back the
    // key that opened its neighbour.
    test(
      'does not pair a half with the one beside it a found key opens',
      () async {
        final run = await recover([line(1, 1), line(2, 1), line(1, 3)]);

        expect(run.reader.lineAttacks, 1);
      },
    );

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

    test('gives up two dictionary keys from one line', () async {
      final run = await recover([
        line(1, 2),
      ], dictionary: '${keyHex(1)}\n${keyHex(2)}\n');

      expect(run.keysOn('0', 'A'), [keyHex(1), keyHex(2)]);
      expect(run.reader.attacked, 0);
    });

    // Each half is checked on its own, so a known key is seen whichever half
    // of whichever line it is in - and the key it shares a line with is still
    // cracked, from attempts made with it.
    test('reports the same keys whichever order its lines come in', () async {
      final dictionary = '${keyHex(1)}\n';
      final forward = await recover([
        line(2, 1),
        line(2, 2),
      ], dictionary: dictionary);
      final backward = await recover([
        line(2, 2),
        line(2, 1),
      ], dictionary: dictionary);

      expect(forward.keysOn('0', 'A'), unorderedEquals([keyHex(1), keyHex(2)]));
      expect(
        backward.keysOn('0', 'A'),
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

      expect(run.keysOn('0', 'A'), [keyHex(1), keyHex(2)]);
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

    expect(run.keysOn('0', 'A'), [keyHex(1), keyHex(2)]);
    expect(run.keysOn('0', 'B'), [keyHex(1)]);
    expect(run.keysOn('1', 'A'), [keyHex(1)]);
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

    expect(run.keysOn('0', 'A'), [keyHex(1), keyHex(2)]);
    expect(run.saved, containsAll([keyHex(1), keyHex(2)]));
    expect(
      run.reader.attacked,
      5,
      reason: 'every half with a partner after it is cracked instead',
    );
  });

  group('a Stop part way through a sector', () {
    test('says it was stopped, not that nothing was found', () async {
      final run = await recover([
        line(1, 2),
        line(2, 3),
        line(3, 3),
      ], onAttack: (controller, _) => controller.stop());

      expect(run.reader.attacked, 1);
      final row = run.rowsOn('0', 'A').single;
      expect(row.key, isNull);
      expect(row.note, l10n.mfHardnestedStopped);
      expect(run.stopped, isTrue);
      expect(
        run.controller.doneUnits,
        0,
        reason: 'the line under way, and those after it, were not finished',
      );
    });

    test('keeps a key it already had, and says nothing more', () async {
      final run = await recover([
        line(1, 1),
        line(2, 3),
        line(3, 3),
      ], onAttack: (controller, _) => controller.stop());

      expect(run.reader.attacked, 1);
      expect(run.rowsOn('0', 'A').map((e) => (e.key, e.note)), [
        (keyHex(1), null),
      ]);
      expect(run.saved, [keyHex(1)]);
    });

    // The "stopped" row is for the sector that was being worked on. One the
    // run never reached was not stopped, it was not started - and a row for
    // every such sector would bury the one that matters.
    test('leaves the sectors it never reached off the summary', () async {
      final run = await recover([
        line(1, 2),
        line(2, 3),
        line(1, 1, sector: 1),
        line(1, 1, sector: 2),
      ], onAttack: (controller, _) => controller.stop());

      expect(run.controller.entries.map((e) => (e.sectorName, e.key, e.note)), [
        ('0', null, l10n.mfHardnestedStopped),
      ]);
    });
  });

  // A reader that cycles through its keys, as the firmware pairs its attempts
  // by sector and key type: every line holds halves of two different keys and
  // none can crack, though each key was used more than once.
  group('a sector where every line mixes two keys', () {
    test('gives up each key the reader used more than once', () async {
      final run = await recover([
        line(1, 2),
        line(3, 1),
        line(2, 3),
        line(1, 2),
      ]);

      expect(run.keysOn('0', 'A'), [keyHex(1), keyHex(2), keyHex(3)]);
      expect(run.saved, containsAll([keyHex(1), keyHex(2), keyHex(3)]));
    });

    // Attempts 1 2 | 3 1 | 2 3 | 1 2 | 3 1 | 2 3. The first 1, 2 and 3 each
    // find their key, and the keys then open every later attempt. Cracking
    // each line as it stands first, as the run used to, cost six cracks that
    // could find nothing before the three that did. #576
    test('finds each key in one crack', () async {
      final run = await recover([
        line(1, 2),
        line(3, 1),
        line(2, 3),
        line(1, 2),
        line(3, 1),
        line(2, 3),
      ]);

      expect(run.keysOn('0', 'A'), [keyHex(1), keyHex(2), keyHex(3)]);
      expect(run.reader.attacked, 3);
    });

    // Eight attempts on, and no further: the first key 1 here is the first
    // attempt, the second is the ninth or the tenth.
    test('pairs an attempt with the next eight, and no later one', () async {
      final near = await recover([
        line(1, 2),
        line(3, 4),
        line(5, 6),
        line(7, 8),
        line(1, 9),
      ]);
      final far = await recover([
        line(1, 2),
        line(3, 4),
        line(5, 6),
        line(7, 8),
        line(9, 1),
      ]);

      expect(near.keysOn('0', 'A'), [keyHex(1)]);
      expect(far.keysOn('0', 'A'), [null]);
    });

    // The second half was already tried against the first, as its first
    // partner: pairing them the other way round is the same attack again.
    test('does not pair a half with one before it', () async {
      final run = await recover([line(1, 2)]);

      expect(run.reader.attacked, 1);
      expect(run.reader.pairsTried, 1);
    });

    // Attempts 1 2 | 3 1 | 2 3. 1 with 2, 3 and the second 1 (key 1); 2 with
    // 3 and the second 2 (key 2) - passing the second 1, which key 1 now
    // opens; 3 with the last 3 (key 3) - passing the second 1 and the 2 the
    // keys found open. Each half a key opens and is passed is a pair that
    // could only repeat a key already found.
    test('does not pair an attempt a key already found opens', () async {
      final run = await recover([line(1, 2), line(3, 1), line(2, 3)]);

      expect(run.keysOn('0', 'A'), [keyHex(1), keyHex(2), keyHex(3)]);
      expect(run.reader.pairsTried, 3 + 2 + 1);
      expect(run.reader.attacked, 3, reason: 'one crack per attempt paired');
    });

    // Attempts 1 2 | 3 1 | 4 5. Key 1 comes from the first crack, which opens
    // the fourth attempt too - so that one is not then paired with the 4 and
    // the 5 after it, two pairs that could only find key 1 again.
    test('does not start a pairing from an attempt already opened', () async {
      final run = await recover([line(1, 2), line(3, 1), line(4, 5)]);

      expect(run.keysOn('0', 'A'), [keyHex(1)]);
      // 1 with 2, 3 and 1; 2 with 3, 4 and 5; 3 with 4 and 5; 4 with 5.
      expect(run.reader.pairsTried, 3 + 3 + 2 + 1);
      expect(run.reader.attacked, 4);
    });

    // A reader that tried a list of keys once each: no pair opens anything,
    // so every attempt meets every partner in reach - eight, less those that
    // would reach past the last attempt: 124 here. Still one crack for each
    // attempt that has a partner, which is all but the last.
    test('cracks each attempt once, however many partners it has', () async {
      final run = await recover([
        for (var i = 0; i < 10; i++) line(2 * i + 1, 2 * i + 2),
      ]);

      expect(run.keysOn('0', 'A'), [null]);
      expect(run.reader.pairsTried, 12 * 8 + (7 + 6 + 5 + 4 + 3 + 2 + 1));
      expect(run.reader.lineAttacks, 10);
      expect(run.reader.attacked, 19);
    });

    // The likeliest reader of all: one alternating a stock key with its own.
    // Every line has a half the dictionary opens, so no line is attacked and
    // only pairing can find the other key.
    test('pairs the halves a dictionary key left over', () async {
      final run = await recover([
        line(1, 2),
        line(1, 2),
      ], dictionary: '${keyHex(1)}\n');

      expect(run.keysOn('0', 'A'), [keyHex(1), keyHex(2)]);
      expect(run.reader.lineAttacks, 0);
      expect(run.reader.attacked, 1);
      expect(run.skippedKnown, 0, reason: 'a pairing is an attack');
    });

    // A dictionary scan is milliseconds on the UI isolate. Asked of every half
    // before any crack, a reader that used one new key on a hundred lines froze
    // the page for two hundred scans. Asked as each half is needed, the first
    // crack finds the key, and the key then opens every half after it without
    // a scan. The dictionary holds an unrelated key, so the run has one to ask.
    test('asks the dictionaries only about the halves it needs', () async {
      final dictionary = '${keyHex(99)}\n';
      final oneKey = await recover([
        for (var i = 0; i < 50; i++) line(1, 1),
      ], dictionary: dictionary);
      final everyKeyOnce = await recover([
        for (var i = 0; i < 10; i++) line(2 * i + 1, 2 * i + 2),
      ], dictionary: dictionary);

      expect(oneKey.filters.first.scans, 9, reason: 'a half and 8 partners');
      expect(
        everyKeyOnce.filters.first.scans,
        20,
        reason: 'each half once, however many times it is a partner',
      );
    });

    // Attempts 1 2 | 3 4: the first line's halves are both cracked before it
    // counts as done, and the second line's first half after.
    test('finishes a line once its halves are cracked', () async {
      final done = <int, int>{};
      final run = await recover(
        [line(1, 2), line(3, 4)],
        onAttack: (controller, attacked) =>
            done[attacked] = controller.doneUnits,
      );

      expect(done, {1: 0, 2: 0, 3: 1});
      expect(run.controller.doneUnits, 2);
    });

    test('stops like any attack', () async {
      final run = await recover(
        [line(1, 2), line(3, 4), line(5, 6)],
        onAttack: (controller, attacked) {
          if (attacked == 3) controller.stop();
        },
      );

      expect(run.reader.attacked, 3, reason: 'no crack after the Stop');
      expect(run.controller.entries.map((e) => (e.key, e.note)), [
        (null, l10n.mfHardnestedStopped),
      ]);
    });

    // Attempts 1 2 | 3 3 | 3 3 | 3 3 | 4 1, with 3 in the dictionary. The
    // middle lines are opened before anything is cracked, so among the halves
    // left open the second 1 is only three after the first - but it is nine
    // attempts on, past the reach.
    test('counts its reach in attempts, not in halves left open', () async {
      final run = await recover([
        line(1, 2),
        line(3, 3),
        line(3, 3),
        line(3, 3),
        line(4, 1),
      ], dictionary: '${keyHex(3)}\n');

      expect(run.keysOn('0', 'A'), [keyHex(3)]);
      // What the test rests on: the middle lines opened, not cracked. With
      // them cracked, the halves left open are counted the same as attempts.
      expect(run.reader.attacked, 3);
    });

    // More than one key fits, so none is reported - and nothing else in the
    // run would say a key the reader surely used never came. #577
    test('names the sector key when more than one key fits', () async {
      recordKeptLines();
      final run = await recover([line(1, 2)], ambiguousOn: {1});

      expect(run.controller.entries.map((e) => (e.key, e.note)), [
        (null, null),
      ]);
      final lines = keptAbout('more than one key fits');
      expect(lines, [
        matches(
          RegExp(
            r'^\[caught\] \[Recover\] mfkey32 on 0/A: more than one key fits '
            r'reader attempt nt=0001[0-9a-f]{4} and a partner, so none was '
            r'reported$',
          ),
        ),
      ]);
      expect(keptLevelOf(lines.single), KeptLevel.caught);
      expect(run.hasFailures, isFalse, reason: 'a miss, not a failure');
    });

    // The nonce names the attempt - here a line's first half, then its second
    // - and is what keeps two such log lines in a row from folding into one.
    test('names each attempt more than one key fits', () async {
      recordKeptLines();
      await recover([line(1, 2), line(3, 4)], ambiguousOn: {1, 2});

      expect(keptAbout('more than one key fits'), [
        contains('nt=0001'),
        contains('nt=0003'),
      ]);
    });

    // Stop is checked before a crack, not before a half with no partner left
    // is passed over: a sector whose last crack saw the Stop ends as it would
    // have without one - no key, and its line counted.
    test('ends a sector whose last crack is done as if not stopped', () async {
      final run = await recover([
        line(1, 2),
      ], onAttack: (controller, _) => controller.stop());

      expect(run.controller.entries.map((e) => (e.key, e.note)), [
        (null, null),
      ]);
      expect(run.controller.doneUnits, 1);
    });
  });

  // Left to propagate, the throw reached the run's own catch, which ends the
  // run before the dictionary write: every key found until then, in any
  // phase, was lost with it.
  group('an attack that throws', () {
    Future<ReaderParts> failOn(
      int attack,
      List<String> lines, {
      Object error = const FormatException('the engine broke'),
    }) => recover(
      lines,
      onAttack: (_, attacked) {
        if (attacked == attack) throw error;
      },
    );

    test('costs its sector key, not the run', () async {
      recordKeptLines();
      final run = await failOn(2, [
        line(1, 1),
        line(2, 3, sector: 1),
        line(4, 4, sector: 2),
      ]);

      expect(run.hasFailures, isTrue);
      expect(run.saved, [keyHex(1), keyHex(4)]);
      expect(run.controller.entries.map((e) => (e.sectorName, e.key, e.note)), [
        ('0', keyHex(1), null),
        ('1', null, l10n.mfAttackFailed),
        ('2', keyHex(4), null),
      ]);
      expect(keptAbout('[Recover] mfkey32 attack failed on 1/A'), isNotEmpty);
    });

    test('pairing across lines costs its sector key, not the run', () async {
      recordKeptLines();
      // The second half of sector 0's first line, whose partners are all on
      // the line after it, throws.
      final run = await failOn(2, [
        line(1, 2),
        line(3, 4),
        line(5, 5, sector: 1),
      ]);

      expect(run.reader.attacked, 3, reason: 'nothing more on sector 0');
      expect(run.saved, [keyHex(5)]);
      expect(run.controller.entries.map((e) => (e.sectorName, e.key, e.note)), [
        ('0', null, l10n.mfAttackFailed),
        ('1', keyHex(5), null),
      ]);
      expect(keptAbout('[Recover] mfkey32 attack failed on 0/A'), isNotEmpty);
    });

    test('says when the engine is missing from the build', () async {
      final run = await failOn(1, [
        line(1, 2),
      ], error: const NativeEngineUnavailable('no library'));

      expect(run.controller.entries.map((e) => (e.key, e.note)), [
        (null, l10n.mfAttackUnavailable),
      ]);
    });

    // A line for each sector key would name its own sector, so the fold could
    // not merge them: one line here is said once, not said twice and folded.
    test('reports a missing engine once, however many keys it costs', () async {
      recordKeptLines();
      final run = await recover([
        line(1, 2),
        line(3, 4, sector: 1),
      ], onAttack: (_, _) => throw const NativeEngineUnavailable('no library'));

      expect(run.controller.entries.map((e) => (e.sectorName, e.note)), [
        ('0', l10n.mfAttackUnavailable),
        ('1', l10n.mfAttackUnavailable),
      ]);
      expect(keptAbout('[Recover] native engine unavailable'), [
        contains('first on 0/A'),
      ]);
    });

    // The rest of the sector's lines are given up - an engine that failed
    // once would fail on each, and say so every time - but they still count
    // as done, or the readout never reaches the end. And the failure has a
    // row beside the key: on its own, that key reads as a sector key finished,
    // when the lines given up might have held another.
    test('keeps what its sector key had found, and the count whole', () async {
      final run = await failOn(2, [line(1, 1), line(2, 3), line(4, 4)]);

      expect(run.reader.attacked, 2);
      expect(run.saved, [keyHex(1)]);
      expect(run.controller.entries.map((e) => (e.key, e.note)), [
        (keyHex(1), null),
        (null, l10n.mfAttackFailed),
      ]);
      expect(run.controller.doneUnits, run.controller.totalUnits);
      expect(run.hasFailures, isTrue);
    });

    // A throw on the third half leaves two more with partners after them - two
    // more cracks on an engine that just broke.
    test('is not tried again on the halves it left', () async {
      final run = await failOn(3, [line(1, 2), line(3, 4), line(5, 6)]);

      expect(run.reader.attacked, 3, reason: 'no crack after it');
    });
  });

  // Backing out of the page abandons the run: the dictionary write is a
  // read-modify-write over a client the page no longer owns.
  test('a page closed part way through a sector writes nothing', () async {
    recordKeptLines();
    late final RecoverController controller;
    final parts = buildRun(
      [line(1, 1), line(2, 2), line(3, 3)],
      onAttack: (attacked) {
        if (attacked == 2) controller.dispose();
      },
    );
    controller = parts.controller;

    await controller.start();

    // First, so a crash is reported as one, with its stack. A throw the reader
    // path does not catch itself ends in the run's own catch, which also stops
    // it before the write - so without this, a crash after the page went reads
    // the same as the clean abandon this test is about.
    expect(keptAbout('Unexpected failure'), isEmpty);
    expect(parts.reader.attacked, 2, reason: 'no line after the page went');
    // A precondition rather than the point: the dictionary filter, then one
    // over K1 and one over K1 and K2 prove the second attack's key, which
    // arrived after the page went, was handled - so the crash check above had
    // something to watch.
    expect(parts.filters, hasLength(3));
    expect(parts.filters.where((f) => !f.disposed), isEmpty);
    expect(parts.client.framesSent, 0, reason: 'and no dictionary write');
  });
}

/// A distinct number for every line built, so no two are exact repeats unless
/// a test reuses one on purpose - the way every real authentication carries a
/// fresh nonce.
var _nonce = 0;

/// The key a half's `nr` names: its low 16 bits. The rest differs per half,
/// as two real `nr` values do.
int _keyIn(int nr) => nr & 0xFFFF;

/// The `ar` a half made with key [id] carries, tied to the card, the nonce and
/// the reader's `nr` as the real one is through the cipher.
int _ar(int uid, int nt, int nr, int id) =>
    (uid ^ nt ^ nr ^ (id * 0x9E3779B1)) & 0xFFFFFFFF;

/// Whether a half was made with key [id].
bool _madeWith(int uid, int nt, int nr, int ar, int id) =>
    _keyIn(nr) == id && ar == _ar(uid, nt, nr, id);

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
  String half(int i, int key) {
    final nt = (i == 0 ? 0x10000 : 0x30000) + _nonce;
    final nr = ((_nonce * 2 + i) << 16) | key;
    return 'nt$i ${hex(nt)} nr$i ${hex(nr)} ar$i ${hex(_ar(uid, nt, nr, key))}';
  }

  _nonce++;
  return 'Sec $sector key $keyType cuid ${hex(uid)} '
      '${half(0, first)} ${half(1, second)}';
}

/// One failed auth made with key [id], as a live emulation sends it.
String liveFailed(
  int id, {
  int sector = 0,
  String keyType = 'A',
  int uid = 0x11111111,
}) {
  String hex(int value) => value.toRadixString(16).padLeft(8, '0');
  final nt = 0x50000 + _nonce;
  final nr = ((_nonce * 2) << 16) | id;
  _nonce++;
  return 'Sec $sector key $keyType failed nt ${hex(nt)} nr ${hex(nr)} '
      'ar ${hex(_ar(uid, nt, nr, id))}';
}

BigInt keyOf(int id) => BigInt.from(0xA0A1A2A30000 + id);
String keyHex(int id) => formatMifareKey(keyOf(id).toInt());

/// Cracks an attempt paired with others as mfkey32 does: one pair at a time,
/// in order, and a pair only when both were made with the same key.
class FakeReaderCrack implements MfKey32Recoverer {
  FakeReaderCrack({this.onAttack, this.ambiguousOn = const {}});

  final void Function(int attacked)? onAttack;

  /// The cracks, by number, that answer "more than one key fits" instead.
  final Set<int> ambiguousOn;

  /// Cracks made: one per attempt paired, however many partners it was tried
  /// against.
  int attacked = 0;

  /// The pairs [pairKey] tried, stopping at the first that cracked: what the
  /// choice of partners decides, where [attacked] counts the cracks.
  int pairsTried = 0;

  /// The cracks whose first partner was the attempt's own line's other half:
  /// a line attacked as logged. Counted by their nonces - a [line] gives its
  /// first half an `nt` from 0x10000 and its second from 0x30000, with the
  /// same low bits.
  int lineAttacks = 0;

  @override
  Future<PairResult> pairKey(
    int uid,
    ReaderAttempt attempt,
    List<ReaderAttempt> partners,
  ) async {
    // Counted on its own line: as the argument of `?.call` it would not be
    // evaluated at all whenever onAttack is null.
    attacked++;
    final other = partners.first;
    if (attempt.nt >> 16 == 0x1 &&
        other.nt >> 16 == 0x3 &&
        attempt.nt & 0xFFFF == other.nt & 0xFFFF) {
      lineAttacks++;
    }
    onAttack?.call(attacked);
    if (ambiguousOn.contains(attacked)) return (key: null, ambiguous: true);
    final id = _keyIn(attempt.nr);
    if (!_madeWith(uid, attempt.nt, attempt.nr, attempt.ar, id)) {
      pairsTried += partners.length;
      return (key: null, ambiguous: false);
    }
    for (final p in partners) {
      pairsTried++;
      if (_madeWith(uid, p.nt, p.nr, p.ar, id)) {
        return (key: keyOf(id), ambiguous: false);
      }
    }
    return (key: null, ambiguous: false);
  }
}

/// Opens a half made with one of the keys it was built over, the way the
/// native trial does - one pass per key, against one half at a time - and
/// answers nothing once disposed, as the native one does.
class FakeReaderKeys implements KnownKeyFilter {
  FakeReaderKeys(Iterable<String> keys) : keys = keys.toSet();

  final Set<String> keys;
  bool disposed = false;

  /// How many times [readerMatch] was asked: one scan each, in the real one.
  int scans = 0;

  @override
  BigInt? readerMatch({
    required int uid,
    required int nt,
    required int nr,
    required int ar,
  }) {
    scans++;
    if (disposed) return null;
    final id = _keyIn(nr);
    final known = keys.contains(keyHex(id)) && _madeWith(uid, nt, nr, ar, id);
    return known ? keyOf(id) : null;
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
  Set<int> ambiguousOn = const {},
}) {
  final client = FakeUploadClient(
    '',
    byPath: {
      pathNonceLog: '${lines.join('\n')}\n',
      mfClassicKeyDict.user: dictionary,
    },
  );
  final reader = FakeReaderCrack(onAttack: onAttack, ambiguousOn: ambiguousOn);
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

/// Runs [lines] to the end, with the page kept open throughout. [onAttack]
/// runs as each crack begins, with the number of attacks so far - to
/// press Stop, read the state, or throw as a failing engine would.
Future<ReaderParts> recover(
  List<String> lines, {
  String dictionary = '',
  void Function(RecoverController controller, int attacked)? onAttack,
  bool foundKeysFilterFails = false,
  Set<int> ambiguousOn = const {},
}) async {
  late final ReaderParts parts;
  parts = buildRun(
    lines,
    dictionary: dictionary,
    onAttack: onAttack == null
        ? null
        : (attacked) => onAttack(parts.controller, attacked),
    foundKeysFilterFails: foundKeysFilterFails,
    ambiguousOn: ambiguousOn,
  );
  addTearDown(parts.controller.dispose);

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
  bool get hasFailures => _saved.hasFailures;
}
