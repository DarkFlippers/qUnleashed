// What can be checked about the Ultralight-C recoverer without a loaded engine.
//
// The search itself is covered where it lives: `qunleashed_ulc_selftest` runs
// known-answer DES and 2TDEA vectors, both LFSR predicates, and a planted-key
// recovery of all four segments, and the library was checked against a real
// card's challenge file against Proxmark3's independent implementation. None of
// that can run from `flutter test`, which never loads a native library.
//
// What is left here is the part this project has no code generation for: three
// tables retyped out of `ulcbrute.h` into Dart, where a reordering compiles,
// analyses and ships, and then fails as "nothing matched" with nothing saying
// why. Each is read back out of the header and compared.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/ulc/ulc_files.dart';
import 'package:qunleashed/pages/tools/ulc/ulc_recoverer.dart';

import 'kept_lines.dart';
import 'native_sources.dart';
import 'ulc_fakes.dart';

// The path comes from `native_sources.dart` rather than being spelled here:
// one fewer place a move of the engine has to find.
const _header = ulcbruteHeaderPath;

String _headerText() => ulcbruteHeader();

/// The integers in a `#define NAME { a, b, c }` list macro.
List<int> _listMacro(String text, String name) {
  // The macro is written over two lines, so the brace list is matched rather
  // than the line.
  final match = RegExp(
    '#define\\s+$name\\s*\\\\?\\s*\\{([^}]*)\\}',
    multiLine: true,
  ).firstMatch(text);
  expect(match, isNotNull, reason: 'no $name in $_header');
  return match!
      .group(1)!
      .split(',')
      .map((piece) => piece.trim())
      .where((piece) => piece.isNotEmpty)
      .map(int.parse)
      .toList();
}

/// The integer in a `#define NAME (value)` or `#define NAME value`.
int _intMacro(String text, String name) {
  final match = RegExp(
    '#define\\s+$name\\s+\\(?(\\d+)\\)?\\s*\$',
    multiLine: true,
  ).firstMatch(text);
  expect(match, isNotNull, reason: 'no $name in $_header');
  return int.parse(match!.group(1)!);
}

/// The `name = number,` members of a C enum body.
Map<String, int> _enumMembers(String text, String name) {
  final body = RegExp(
    'enum\\s+$name\\s*\\{(.*?)\\n\\};',
    dotAll: true,
  ).firstMatch(text);
  expect(body, isNotNull, reason: 'no enum $name in $_header');
  final members = <String, int>{};
  for (final match in RegExp(
    r'^\s*([A-Z0-9_]+)\s*=\s*(-?\d+)\s*,',
    multiLine: true,
  ).allMatches(body!.group(1)!)) {
    members[match.group(1)!] = int.parse(match.group(2)!);
  }
  expect(members, isNotEmpty, reason: 'enum $name parsed to nothing');
  return members;
}

void main() {
  group('the header is still readable the way these tests read it', () {
    // A guard that parses nothing passes every comparison below. Upstream
    // reformatting the header, or this suite running from the wrong directory,
    // both empty these - and without this the build stays green having compared
    // nothing at all.
    test('the file is there and carries the three tables', () {
      final text = _headerText();
      expect(text, contains('ULCBRUTE_SEGMENT_FOR_WIPED'));
      expect(text, contains('enum ulcbrute_lfsr'));
      expect(text, contains('enum ulcbrute_status'));
    });
  });

  group('the segment order matches the header', () {
    // The single most load-bearing table in the feature and the one nothing
    // else would catch. A search needs exactly four unknown key bytes, so the
    // steps run from the most-erased nonce backwards, and which segment each
    // nonce constrains is a permutation - because each 8-byte half of the key
    // sits in its pages in reverse byte order. Pair them in index order and all
    // four searches sweep 2^28 candidates and find nothing.
    test('ulcSegmentForWiped is ULCBRUTE_SEGMENT_FOR_WIPED', () {
      expect(
        ulcSegmentForWiped,
        _listMacro(_headerText(), 'ULCBRUTE_SEGMENT_FOR_WIPED'),
      );
    });

    test('it is a permutation of the four segments', () {
      // Not implied by the above: a header typo would be copied faithfully.
      // Every segment has to be recovered exactly once, and a duplicate would
      // leave one of them zero in a key the page then offers to write.
      expect(ulcSegmentForWiped.toSet(), {0, 1, 2, 3});
      expect(ulcStepOrder.toSet(), {0, 1, 2, 3});
    });

    test('the steps run from the most erased nonce to the least', () {
      // Downwards, and this is the direction rather than an ordering
      // preference: at three pages erased, three segments are known to be zero
      // and the one still intact is the only unknown. Upwards, the first search
      // has twelve unknown bytes and 2^84 candidates.
      expect(ulcStepOrder, [3, 2, 1, 0]);
      expect(ulcStepOrder.first, ulcSegments - 1);
    });

    test('there are as many steps as segments, and as the header says', () {
      final text = _headerText();
      expect(ulcSegments, _intMacro(text, 'ULCBRUTE_SEGMENTS'));
      expect(ulcStepOrder, hasLength(ulcSegments));
      expect(ulcSegmentForWiped, hasLength(ulcSegments));
      expect(ulcKeyBytes, _intMacro(text, 'ULCBRUTE_KEY_SIZE'));
      expect(ulcNonceBytes, _intMacro(text, 'ULCBRUTE_NONCE_SIZE'));
      expect(ulcSegmentBytes * ulcSegments, ulcKeyBytes);
    });
  });

  group('the generator codes match the header', () {
    test('every ulcbrute_lfsr value has the same number in Dart', () {
      final members = _enumMembers(_headerText(), 'ulcbrute_lfsr');

      expect(members, hasLength(UlcLfsr.values.length));
      expect(members['ULCBRUTE_LFSR_NONE'], UlcLfsr.none.code);
      expect(members['ULCBRUTE_LFSR_ULCG'], UlcLfsr.ulcg.code);
      expect(members['ULCBRUTE_LFSR_MFC'], UlcLfsr.mifareClassic.code);
    });

    test('an unknown code reads as none rather than as a generator', () {
      // The engine returning a value this build has never heard of must not
      // become "ULCG" by landing on an index. And none must never be shown as
      // "this card is genuine": it is also what a chip nobody has catalogued
      // and a mis-collected nonce answer.
      expect(UlcLfsr.fromCode(99), UlcLfsr.none);
      expect(UlcLfsr.fromCode(-1), UlcLfsr.none);
      expect(UlcLfsr.none.label, isNot(contains('genuine')));
    });
  });

  group('the status codes match the header', () {
    test('each one maps to the outcome its comment describes', () {
      final members = _enumMembers(_headerText(), 'ulcbrute_status');

      expect(ulcOutcomeFor(members['ULCBRUTE_OK']!), UlcOutcome.found);
      expect(ulcOutcomeFor(members['ULCBRUTE_STOPPED']!), UlcOutcome.stopped);
      expect(
        ulcOutcomeFor(members['ULCBRUTE_NOT_FOUND']!),
        UlcOutcome.nothingMatched,
      );
      // The header reserves BUSY and says this engine never returns it, so it
      // has no outcome of its own: it falls in with every other status this
      // build has no name for, as "the build is wrong" rather than an answer
      // about the card.
      expect(ulcOutcomeFor(members['ULCBRUTE_BUSY']!), UlcOutcome.engineFault);
      expect(
        ulcOutcomeFor(members['ULCBRUTE_BAD_ARGS']!),
        UlcOutcome.engineFault,
      );
    });

    test('the five shared codes still mean what the other engines mean', () {
      // `ulcbrute.h` promises these numbers are faaccrack's, so that the three
      // Dart mappings cannot come to disagree about what -3 is. Checked here
      // against the numbers rather than against that header, because the
      // promise is what matters and it is cheap to pin.
      expect(ulcOutcomeFor(0), UlcOutcome.found);
      expect(ulcOutcomeFor(-2), UlcOutcome.engineFault);
      expect(ulcOutcomeFor(-3), UlcOutcome.stopped);
      expect(ulcOutcomeFor(-4), UlcOutcome.engineFault);
      expect(ulcOutcomeFor(-10), UlcOutcome.nothingMatched);
    });

    test('a status this build has never seen is a fault, not an answer', () {
      // "This build is wrong" rather than a verdict about the card, which is
      // the safe default: the alternative is telling a user their counterfeit
      // is unrecoverable and letting them wipe the challenge file.
      expect(ulcOutcomeFor(-99), UlcOutcome.engineFault);
      expect(ulcOutcomeFor(7), UlcOutcome.engineFault);
    });
  });

  // The function that decides which searches to *skip*, and the one piece of
  // the recoverer the Dart suite can reach without a loaded engine: `recover`
  // calls `detectLfsr` first, which needs the library. It is worth reaching,
  // because a count one too high returns `found` with zeros in the segments
  // that were never searched - and a key with zeros in it is not all-zero, so
  // `UlcRestoreFile.render`'s guard passes it, the restore file is written, and
  // the firmware puts it on a card whose own key is already erased.
  group('resuming a stopped run', () {
    List<int> segment(int value) => List.filled(ulcSegmentBytes, value);

    /// The segments in the order the walk finds them, as a controller holds
    /// them: by segment index, not by step.
    List<List<int>?> held(int count) {
      final found = List<List<int>?>.filled(ulcSegments, null);
      for (var step = 0; step < count; step++) {
        final index = ulcSegmentForWiped[ulcStepOrder[step]];
        found[index] = segment(step + 1);
      }
      return found;
    }

    test('nothing held starts at the first step', () {
      final key = Uint8List(ulcKeyBytes);
      expect(NativeUlcRecoverer.resumeStep(key, null), 0);
      expect(NativeUlcRecoverer.resumeStep(key, held(0)), 0);
      expect(key, everyElement(0));
    });

    test('a prefix resumes after it, with those bytes in place', () {
      for (var count = 1; count <= ulcSegments; count++) {
        final key = Uint8List(ulcKeyBytes);
        expect(
          NativeUlcRecoverer.resumeStep(key, held(count)),
          count,
          reason: '$count segment(s) held means $count step(s) already done',
        );
        for (var step = 0; step < count; step++) {
          final index = ulcSegmentForWiped[ulcStepOrder[step]];
          expect(
            key.sublist(
              index * ulcSegmentBytes,
              index * ulcSegmentBytes + ulcSegmentBytes,
            ),
            segment(step + 1),
            reason: 'seeded at the segment it belongs to, not at the step',
          );
        }
      }
    });

    test('a hole stops the resume there, and what is past it is dropped', () {
      // Cannot happen - the steps complete in order - but if it did, resuming
      // past the hole would search with a base key whose earlier segment is
      // still zero, which finds nothing four times over.
      final found = held(3);
      found[ulcSegmentForWiped[ulcStepOrder[1]]] = null;
      final key = Uint8List(ulcKeyBytes);

      expect(NativeUlcRecoverer.resumeStep(key, found), 1);
      final dropped = ulcSegmentForWiped[ulcStepOrder[2]];
      expect(
        key.sublist(
          dropped * ulcSegmentBytes,
          dropped * ulcSegmentBytes + ulcSegmentBytes,
        ),
        everyElement(0),
        reason:
            'the segment past the hole must not be seeded from, or the '
            'step that would have found it is skipped and its bytes stay zero',
      );
    });

    test('a segment of the wrong width is not trusted', () {
      final found = held(2);
      found[ulcSegmentForWiped[ulcStepOrder[0]]] = const [1, 2, 3];
      expect(NativeUlcRecoverer.resumeStep(Uint8List(ulcKeyBytes), found), 0);
    });

    test('a short list is not a range error', () {
      expect(
        NativeUlcRecoverer.resumeStep(Uint8List(ulcKeyBytes), const []),
        0,
      );
      expect(
        NativeUlcRecoverer.resumeStep(Uint8List(ulcKeyBytes), [
          List.filled(ulcSegmentBytes, 9),
        ]),
        // Whether that one segment is the first of the walk decides it, so this
        // asserts the mapping rather than a constant.
        ulcSegmentForWiped[ulcStepOrder[0]] == 0 ? 1 : 0,
      );
    });
  });

  group('the folders are the ones the firmware uses', () {
    test('and they are not the same folder', () {
      // Separate on purpose: this app only ever creates files in the restore
      // folder, so it never has to rewrite the one file that is an erased
      // card's only way back.
      expect(ulcRecoveryDir, '/ext/nfc/.ulc_recovery');
      expect(ulcRestoreDir, '/ext/nfc/.ulc_restore');
      expect(ulcRecoveryDir, isNot(ulcRestoreDir));
    });
  });

  // #822: the self-test runs in an isolate of its own, and a line logged there
  // is lost in a release build unless `spawnAttackIsolate` carries it over. What
  // was left was a bare status, which reads as an engine that calculates wrongly.
  test('an engine that is not there says what is missing', () async {
    recordKeptLines();
    final challenges = UlcChallengeFile.parse(
      ulcFixtureFile,
      fileName: ulcFixtureName,
    ).challenges!;

    final recovery = await NativeUlcRecoverer().recover(challenges: challenges);

    expect(recovery.outcome, UlcOutcome.engineFault);
    expect(
      keptLines,
      contains(startsWith('[warning] [ULC] self-test unavailable: ')),
    );
  });
}
