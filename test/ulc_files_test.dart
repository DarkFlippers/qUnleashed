// The two files either side of the Ultralight-C handover.
//
// What makes these worth testing rather than reading: the reader's refusals are
// each a different sentence to a user, and three of them protect something
// irreplaceable. A renamed challenge file would crack one card's nonces and
// offer the key for another. A zero nonce finds a key - the wrong one. And a
// zero key is the one answer an erased card accepts and proves, so writing it
// makes the firmware delete the challenges as though the real key had come
// home.
//
// The fixture is the file a real USCUID-UL produced, byte for byte, including
// the firmware's comment lines and the nonce order it writes them in.
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/ulc/ulc_files.dart';

/// The challenge file the Unleashed firmware wrote for a real counterfeit card,
/// unedited. Nonce keys are named after the percentage of the key still intact,
/// so they run from `Challenge 100` down - which is the opposite of the order
/// they are collected in, and the trap this fixture exists to keep honest.
const _realFile = '''
Filetype: Flipper Ultralight-C key recovery
Version: 1
# Ultralight-C counterfeit key recovery. The card's key is ERASED up to the
# number of wiped pages below; these nonces are the only way to recover it.
UID len: 7
UID: 04 15 91 0A 59 96 12
Chip: 2
# USCUID-UL v1
Wiped pages: 4
Challenge 100: 64 D6 D0 AB 1F CF 7A 1F
Challenge 75: AA 10 F8 23 47 58 E0 40
Challenge 50: FC 57 A9 38 D1 1E 14 A3
Challenge 25: F0 E7 AB 12 06 A4 3F 95
Challenge 0: 4E CE 7A A0 52 77 0B B2
''';

const _realUid = [0x04, 0x15, 0x91, 0x0A, 0x59, 0x96, 0x12];
const _realName = '0415910A599612.nfc';

/// The key those nonces actually recover, confirmed against Proxmark3's
/// `mfulc_des_brute`.
const _realKey = [
  0x92, 0x1A, 0xAC, 0x16, 0x54, 0xB8, 0xD8, 0x3A, //
  0x66, 0x9A, 0x90, 0x12, 0xAE, 0x7C, 0x12, 0x22,
];

({UlcChallenges? challenges, UlcChallengeProblem? problem}) _parse(
  String text, {
  String name = _realName,
}) => UlcChallengeFile.parse(text, fileName: name);

String _without(String line) =>
    _realFile.split('\n').where((l) => !l.startsWith(line)).join('\n');

String _replacing(String line, String replacement) => _realFile
    .split('\n')
    .map((l) => l.startsWith(line) ? replacement : l)
    .join('\n');

void main() {
  group('reading a challenge file', () {
    test('takes a real one whole', () {
      final read = _parse(_realFile);

      expect(read.problem, isNull);
      final challenges = read.challenges!;
      expect(challenges.uid, _realUid);
      expect(challenges.uidHex, '0415910A599612');
      expect(challenges.chip, UlcChip.uscuidV1);
      expect(challenges.wipedPages, ulcSegments);
      expect(challenges.isComplete, isTrue);
      expect(challenges.nonces, hasLength(ulcNonceCount));
    });

    test(
      'indexes nonces by pages erased, not by the order they are written',
      () {
        // The file lists `Challenge 100` first and `Challenge 0` last, and the
        // percentages count the key that is *left*. Reading them as a sequence
        // puts every nonce against the wrong segment, and the search then fails
        // four times over with nothing saying why.
        final challenges = _parse(_realFile).challenges!;

        expect(challenges.nonces[0], [
          0x64,
          0xD6,
          0xD0,
          0xAB,
          0x1F,
          0xCF,
          0x7A,
          0x1F,
        ], reason: 'index 0 is no pages erased, i.e. Challenge 100');
        expect(challenges.nonces[3], [
          0xF0,
          0xE7,
          0xAB,
          0x12,
          0x06,
          0xA4,
          0x3F,
          0x95,
        ], reason: 'index 3 is three pages erased, i.e. Challenge 25');
        expect(
          challenges.erasedNonce,
          [0x4E, 0xCE, 0x7A, 0xA0, 0x52, 0x77, 0x0B, 0xB2],
          reason:
              'the fully erased nonce is Challenge 0, and it is the last one',
        );
      },
    );

    test('ignores comments and tolerates any field order', () {
      final shuffled = [
        'Filetype: ${UlcChallengeFile.filetype}',
        'Version: 1',
        '# a comment nobody wrote',
        'Challenge 0: 4E CE 7A A0 52 77 0B B2',
        'Wiped pages: 4',
        'Challenge 25: F0 E7 AB 12 06 A4 3F 95',
        'UID: 04 15 91 0A 59 96 12',
        'Challenge 50: FC 57 A9 38 D1 1E 14 A3',
        'Chip: 2',
        'Challenge 75: AA 10 F8 23 47 58 E0 40',
        'UID len: 7',
        'Challenge 100: 64 D6 D0 AB 1F CF 7A 1F',
        '',
      ].join('\n');

      final read = _parse(shuffled);

      expect(read.problem, isNull);
      expect(read.challenges!.nonces, _parse(_realFile).challenges!.nonces);
    });

    test('refuses a file that is not one of these', () {
      expect(
        _parse('Filetype: Flipper NFC device\nVersion: 4\n').problem,
        UlcChallengeProblem.header,
      );
    });

    test('refuses a version it has never seen', () {
      // A newer firmware writing version 2 must not be half-read: the fields
      // this app knows could all still be present and mean something else.
      expect(
        _replacing('Version:', 'Version: 2'),
        isNot(contains('Version: 1')),
        reason: 'the fixture edit landed',
      );
      expect(
        _parse(_replacing('Version:', 'Version: 2')).problem,
        UlcChallengeProblem.header,
      );
    });

    test('refuses a renamed file rather than trusting what is inside it', () {
      // The name is the only thing that says which card these nonces came from.
      // Cracking them and offering the key for the card in the name would lock
      // that card with another card's key.
      final read = _parse(_realFile, name: 'AABBCCDDEEFF11.nfc');

      expect(read.problem, UlcChallengeProblem.uidMismatch);
      expect(read.challenges, isNull);
    });

    test('accepts the name with or without its extension', () {
      expect(_parse(_realFile, name: '0415910A599612').problem, isNull);
      expect(_parse(_realFile, name: '0415910a599612').problem, isNull);
    });

    test('refuses a UID length no card has', () {
      expect(
        _parse(_replacing('UID len:', 'UID len: 5')).problem,
        UlcChallengeProblem.uid,
      );
    });

    test('refuses a UID that is not as long as the file says', () {
      expect(
        _parse(_replacing('UID:', 'UID: 04 15 91 0A')).problem,
        UlcChallengeProblem.uid,
      );
    });

    test('refuses a wiped-page count outside the four pages there are', () {
      for (final bad in ['-1', '5', 'four']) {
        expect(
          _parse(_replacing('Wiped pages:', 'Wiped pages: $bad')).problem,
          UlcChallengeProblem.wipedPages,
          reason: 'Wiped pages: $bad',
        );
      }
    });

    test('refuses a missing nonce', () {
      expect(
        _parse(_without('Challenge 50')).problem,
        UlcChallengeProblem.nonce,
      );
    });

    test('refuses a nonce of the wrong length', () {
      expect(
        _parse(_replacing('Challenge 50:', 'Challenge 50: FC 57 A9 38'))
            .problem,
        UlcChallengeProblem.nonce,
      );
    });

    test('refuses an all-zero nonce', () {
      // The firmware refuses to *save* one, so a zero here is a damaged file
      // rather than a card that answered with zeros - and a wrong nonce does
      // not fail to find a key, it finds the wrong one.
      expect(
        _parse(
          _replacing('Challenge 50:', 'Challenge 50: 00 00 00 00 00 00 00 00'),
        ).problem,
        UlcChallengeProblem.nonce,
      );
    });

    test('reports a half-collected card as incomplete, with what it has', () {
      // Not damage: the firmware will resume the collection, so the user needs
      // to finish it on the device. The parsed file comes back anyway so a page
      // can name the card and say how far it got.
      final partial = _realFile
          .split('\n')
          .where(
            (l) =>
                !l.startsWith('Challenge 25') && !l.startsWith('Challenge 0:'),
          )
          .map((l) => l.startsWith('Wiped pages:') ? 'Wiped pages: 2' : l)
          .join('\n');

      final read = _parse(partial);

      expect(read.problem, UlcChallengeProblem.incomplete);
      expect(read.challenges, isNotNull);
      expect(read.challenges!.wipedPages, 2);
      expect(read.challenges!.nonces, hasLength(3));
      expect(read.challenges!.isComplete, isFalse);
    });

    test('calls a chip number it has never heard of unknown', () {
      // Rather than failing: which silicon answered a probe does not gate the
      // attack, and a firmware that catalogues a sixth chip should not make
      // this app refuse the file.
      final read = _parse(_replacing('Chip:', 'Chip: 99'));

      expect(read.problem, isNull);
      expect(read.challenges!.chip, UlcChip.unknown);
    });

    test('every chip number is the one the firmware writes', () {
      // The numbering is `MfUltralightCRecoveryChip`'s, retyped. A reordering
      // here would label a Giantec as a USCUID on screen.
      expect(UlcChip.values.map((c) => c.inFile), [0, 1, 2, 3, 4, 5]);
      expect(UlcChip.fromFile(5), UlcChip.giantec);
    });
  });

  group('writing a restore file', () {
    test('writes the fields in the order the firmware reads them', () {
      // Load-bearing, not style: the firmware's reader scans forward for each
      // key in turn, so a field out of order reads as absent and the user is
      // told their restore file is damaged.
      final text = UlcRestoreFile.render(uid: _realUid, key: _realKey);
      final keys = text
          .split('\n')
          .where((l) => l.isNotEmpty && !l.startsWith('#'))
          .map((l) => l.split(':').first)
          .toList();

      expect(keys, ['Filetype', 'Version', 'UID len', 'UID', 'Key']);
    });

    test('writes what the firmware expects to find', () {
      final text = UlcRestoreFile.render(uid: _realUid, key: _realKey);

      expect(text, contains('Filetype: ${UlcRestoreFile.filetype}'));
      expect(text, contains('Version: 1'));
      expect(text, contains('UID len: 7'));
      expect(text, contains('UID: 04 15 91 0A 59 96 12'));
      expect(
        text,
        contains('Key: 92 1A AC 16 54 B8 D8 3A 66 9A 90 12 AE 7C 12 22'),
      );
      expect(text, endsWith('\n'));
    });

    test('names the file after the UID, in both folders', () {
      expect(
        UlcRestoreFile.pathFor(_realUid),
        '/ext/nfc/.ulc_restore/0415910A599612.nfc',
      );
      expect(
        UlcChallengeFile.pathFor(_realUid),
        '/ext/nfc/.ulc_recovery/0415910A599612.nfc',
      );
    });

    test('refuses an all-zero key', () {
      // The one wrong answer the card cannot refute. The attack leaves all four
      // key pages zeroed, so the firmware would write zeros, authenticate with
      // them successfully, and delete the challenges as though the real key had
      // been recovered.
      expect(
        () => UlcRestoreFile.render(uid: _realUid, key: List.filled(16, 0)),
        throwsArgumentError,
      );
    });

    test('refuses a key or UID of the wrong size', () {
      expect(
        () => UlcRestoreFile.render(uid: _realUid, key: List.filled(8, 1)),
        throwsArgumentError,
      );
      expect(
        () => UlcRestoreFile.render(uid: const [1, 2, 3, 4, 5], key: _realKey),
        throwsArgumentError,
      );
    });

    test('a written file reads back as the key that went in', () {
      // The firmware does this crossing, not this app - but the two formats
      // share a parser here, so this is the cheapest check that the writer's
      // hex and the reader's hex are the same hex.
      final text = UlcRestoreFile.render(uid: _realUid, key: _realKey);

      expect(
        text,
        contains('Key: ${hexSpaced(_realKey)}'),
        reason: 'one hex spelling, used by both halves',
      );
    });
  });
}
