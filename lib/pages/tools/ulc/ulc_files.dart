// The two files either side of the Ultralight-C handover, and the folders they
// live in.
//
// The firmware erases a counterfeit's key four bytes at a time and writes the
// nonce each state produced into `.ulc_recovery/<UID>.nfc`. Nothing in the
// firmware can crack them - that is this app's half - and nothing in the
// firmware writes the answer back either: it reads it from
// `.ulc_restore/<UID>.nfc`, writes those bytes onto the card, proves them with a
// real authentication and only then deletes the two files.
//
// So this module is the whole contract. `mf_ultralight_key_recovery.h` in the
// Unleashed firmware is the other side of it and documents both formats; what is
// written here has to stay readable by *that* code, which is on a device the
// user may not have updated. Nothing is added to either file speculatively.
//
// Both are FlipperFormat text: `Key: value` lines, `#` comments, hex as
// space-separated upper-case bytes. The reader here is tolerant and
// order-independent, because reading a file someone may have hand-edited is
// worth being generous about. The writer is not: the firmware's reader scans
// forward key by key, so the order [UlcRestoreFile.render] emits is load-bearing
// and a field in the wrong place reads as a missing one.
import 'dart:convert';

import '../../../services/logging.dart';

/// Where the firmware leaves a card's collected nonces.
///
/// Hidden, and that is the firmware's choice rather than this app's: the folder
/// is not meant to be browsed, and a file in it means a card somewhere is
/// sitting with its key erased.
const ulcRecoveryDir = '/ext/nfc/.ulc_recovery';

/// Where the answer goes. A separate folder on purpose - this app only ever
/// *creates* files here, so it never has to rewrite the one file that is an
/// erased card's only way back.
const ulcRestoreDir = '/ext/nfc/.ulc_restore';

/// What the firmware names these files, both folders alike.
const ulcFileExtension = '.nfc';

/// Key pages the attack erases, which is also how many of the file's nonces
/// constrain a segment each - one apiece, the fifth constraining none - and how
/// many searches a recovery runs.
const ulcSegments = 4;

/// Nonces a complete challenge file carries: one per erase step, plus the one
/// taken before any page was touched.
const ulcNonceCount = ulcSegments + 1;

/// Bytes in one nonce, i.e. one DES block.
const ulcNonceBytes = 8;

/// Bytes in a 2TDEA key.
const ulcKeyBytes = 16;

/// Bytes one search recovers: a quarter of the key, and one key page.
const ulcSegmentBytes = ulcKeyBytes ~/ ulcSegments;

/// The UID lengths ISO14443-3A allows, and the firmware's own check.
const ulcUidLengths = {4, 7, 10};

/// Which card's generator a challenge file says it came from.
///
/// The numbers are the firmware's `MfUltralightCRecoveryChip`, written into the
/// file as `Chip:`. Retyped rather than derived - this project has no code
/// generation - so a number the firmware adds without a name here arrives as
/// [unknown], which is what the firmware itself calls a card it could not
/// place.
///
/// Not the same question as which LFSR the nonces satisfy. This is the silicon a
/// probe identified; the search needs the recurrence, which it works out from
/// the nonces themselves. A chip nobody has catalogued still cracks if its
/// nonces match a known recurrence, so nothing here gates the attack.
enum UlcChip {
  unknown(0, 'Unknown chip'),
  feijuFj8010(1, 'Feiju FJ8010'),
  uscuidV1(2, 'USCUID-UL v1'),
  uscuidV2(3, 'USCUID-UL v2'),
  uscuid(4, 'USCUID-UL'),
  giantec(5, 'Giantec GT23SC4489');

  const UlcChip(this.inFile, this.label);

  /// The value the firmware writes as `Chip:`.
  final int inFile;

  /// What the firmware's own `chip_name()` calls it, so the app and the device
  /// agree on screen.
  final String label;

  static UlcChip fromFile(int value) => values.firstWhere(
    (chip) => chip.inFile == value,
    orElse: () => UlcChip.unknown,
  );
}

/// Why a challenge file could not be used.
enum UlcChallengeProblem {
  /// Not a challenge file at all, or a version this app does not know. A newer
  /// firmware writing version 2 lands here rather than being half-read.
  header,

  /// `UID len` absent, not 4, 7 or 10, or `UID` missing or the wrong length.
  uid,

  /// The UID inside the file is not the one its name claims.
  ///
  /// Its own problem rather than folded into [uid], because the file is intact
  /// and the fault is that it was renamed or copied - and acting on it would
  /// crack one card's nonces and offer the key for another.
  uidMismatch,

  /// `Wiped pages` absent or outside 0..4.
  wipedPages,

  /// A nonce the file should carry is missing, malformed, or all zero.
  ///
  /// All zero is refused rather than loaded: the firmware refuses to *write* one,
  /// so a zero here is a damaged file, and a wrong nonce does not fail to find a
  /// key - it finds the wrong one.
  nonce,

  /// Fewer than four pages were erased, so no segment has a single unknown and
  /// there is nothing to search.
  ///
  /// Not damage. The card is mid-collection and the firmware will resume it; the
  /// user needs to finish that on the device, which is a different sentence from
  /// "this file is broken".
  incomplete,
}

/// A card's collected nonces, as read off the device.
///
/// Minted only by [UlcChallengeFile.parse], which is what makes the invariants
/// below properties of the type rather than of one reader: the nonce count
/// agrees with [wipedPages], and the two lists cannot be written to by anything
/// that is handed one. The controller was wrapping its own copies in
/// `List.unmodifiable` at its boundary, which is the tell that the value should
/// have arrived that way.
class UlcChallenges {
  UlcChallenges._({
    required List<int> uid,
    required this.chip,
    required List<List<int>> nonces,
  }) : uid = List.unmodifiable(uid),
       // Deeply: the outer `unmodifiable` froze the list of nonces and left
       // every nonce inside it the growable list the parser built, so a holder
       // could still rewrite the bytes a key is searched against. The
       // controller gets this right for its own segments one file over.
       nonces = List.unmodifiable(nonces.map(List<int>.unmodifiable));

  /// The card's UID, which is also its file name.
  final List<int> uid;

  final UlcChip chip;

  /// Key pages zeroed when the file was last written, 0..[ulcSegments].
  ///
  /// Derived, not stored. The file carries one nonce per state, from the key
  /// intact to the last page erased, so this count *is* the list length less
  /// one - and keeping both meant the only thing holding them in step was an
  /// `assert`, which a release build strips. This value decides which key page
  /// a resume erases next, so it does not get to be approximately right in the
  /// build that ships.
  int get wipedPages => nonces.length - 1;

  /// One nonce per erase step, indexed by how many pages were zeroed when it
  /// was taken - the same indexing the file's own keys use, and what
  /// [wipedPages] is counted from.
  final List<List<int>> nonces;

  /// The UID as the file name and the firmware's screens spell it.
  ///
  /// `late final` rather than a getter: it is on the card summary's build path,
  /// which reruns on every progress report of a search that lasts minutes.
  late final String uidHex = hexCompact(uid);

  /// Whether every nonce a full recovery needs is here.
  bool get isComplete => wipedPages == ulcSegments;

  /// The nonce taken with the key fully erased, which is the one the generator
  /// is identified from - and the one that constrains nothing, because a key of
  /// all zeros has nothing left to learn.
  ///
  /// Named `Challenge 0` in the file, after the percentage of the key still
  /// intact. Reading that as "the first nonce" is the mistake this getter exists
  /// to make impossible.
  ///
  /// Throws when the collection is unfinished, which is a reachable value: a
  /// half-collected card is parsed and published so the page can name it. A
  /// sentence rather than the `RangeError` an index would raise, because the
  /// getter reads as safe and the fourth caller will be the one that forgets.
  List<int> get erasedNonce {
    if (!isComplete) {
      throw StateError(
        'no erased-key nonce: $wipedPages of $ulcSegments pages are erased',
      );
    }
    return nonces[ulcSegments];
  }
}

/// What reading a challenge file answers.
///
/// Three of the four combinations are legal and the caller has to test them in
/// one order: a [problem] of [UlcChallengeProblem.incomplete] comes back *with*
/// [challenges], so "is there a problem" cannot be the first question. Both
/// null is the clean read; neither null in any other case means the file is
/// refused and [challenges] is null.
///
/// [detail] is the value that was wrong, for a log line - the enum is what the
/// page turns into a sentence. Null for `incomplete`, which is the firmware
/// working as intended.
typedef UlcChallengeRead = ({
  UlcChallenges? challenges,
  UlcChallengeProblem? problem,
  String? detail,
});

/// Reads `.ulc_recovery/<UID>.nfc`.
class UlcChallengeFile {
  const UlcChallengeFile._();

  static const filetype = 'Flipper Ultralight-C key recovery';
  static const version = 1;

  /// The file's nonce keys, indexed by how many key pages were erased when each
  /// was taken.
  ///
  /// Named after the percentage of the key still *intact*, which runs the other
  /// way: index 0 is `Challenge 100`.
  static const nonceKeys = [
    'Challenge 100',
    'Challenge 75',
    'Challenge 50',
    'Challenge 25',
    'Challenge 0',
  ];

  /// Where a card's challenge file lives.
  static String pathFor(List<int> uid) =>
      '$ulcRecoveryDir/${hexCompact(uid)}$ulcFileExtension';

  /// Parses [text], which came off the device under the name [fileName].
  ///
  /// [fileName] is checked against the UID inside, because the name is the only
  /// thing that says which card these nonces belong to and a renamed file would
  /// hand one card's key to another. Pass the base name with or without the
  /// extension.
  ///
  /// Returns the problem rather than throwing: every one of them is something
  /// the user has to be told in words, and several are not faults at all.
  ///
  /// One log line per call, written here rather than at each refusal. The
  /// [UlcChallengeProblem] is what the page turns into a sentence; what a bug
  /// report needs on top of it is the value that was wrong, which the enum
  /// cannot carry - so each check hands back a detail and this is where the two
  /// are put together. Seven call sites saying the same thing in seven ways is
  /// also seven entries against `caught_budget_test.dart` for one event.
  static UlcChallengeRead parse(String text, {required String fileName}) {
    final read = _read(_parseFields(text), fileName);
    if (read.detail != null) {
      LogService.caught('[ULC] $fileName: ${read.detail}');
    }
    // Returned whole rather than rebuilt without `detail`: callers ignore it,
    // and a second shape for the same answer is a second thing to keep in step.
    return read;
  }

  /// [parse] without the logging, so there is one exit point to log at.
  ///
  /// [detail] is set for everything worth a line, which is every problem except
  /// [UlcChallengeProblem.incomplete]: a card part way through a collection is
  /// the firmware working as intended and says nothing about this file.
  static UlcChallengeRead _read(_Fields fields, String fileName) {
    UlcChallengeRead fail(UlcChallengeProblem problem, String detail) =>
        (challenges: null, problem: problem, detail: detail);

    if (fields.header != filetype || fields.version != version) {
      return fail(
        UlcChallengeProblem.header,
        'not a challenge file this app reads - type "${fields.header}", '
        'version ${fields.version}',
      );
    }

    final length = fields.numbers['UID len'];
    if (length == null || !ulcUidLengths.contains(length)) {
      return fail(UlcChallengeProblem.uid, 'UID len is $length');
    }
    final uid = fields.hex['UID'];
    if (uid == null || uid.length != length) {
      return fail(
        UlcChallengeProblem.uid,
        'UID is ${uid?.length} bytes, not $length',
      );
    }

    final expected = fileName
        .replaceAll(ulcFileExtension, '')
        .trim()
        .toUpperCase();
    if (expected != hexCompact(uid)) {
      return fail(
        UlcChallengeProblem.uidMismatch,
        'holds UID ${hexCompact(uid)}, so it was renamed or copied from '
        'another card',
      );
    }

    final wiped = fields.numbers['Wiped pages'];
    if (wiped == null || wiped < 0 || wiped > ulcSegments) {
      return fail(UlcChallengeProblem.wipedPages, 'Wiped pages is $wiped');
    }

    final nonces = <List<int>>[];
    for (var i = 0; i <= wiped; i++) {
      final nonce = fields.hex[nonceKeys[i]];
      if (nonce == null || nonce.length != ulcNonceBytes) {
        return fail(
          UlcChallengeProblem.nonce,
          '${nonceKeys[i]} is missing or not $ulcNonceBytes bytes',
        );
      }
      // The firmware refuses to *save* a zero nonce, so one here is damage
      // rather than a card that answered with zeros - and a wrong nonce does
      // not fail to find a key, it finds the wrong one.
      if (nonce.every((byte) => byte == 0)) {
        return fail(UlcChallengeProblem.nonce, '${nonceKeys[i]} is all zero');
      }
      nonces.add(nonce);
    }

    final challenges = UlcChallenges._(
      uid: uid,
      chip: UlcChip.fromFile(fields.numbers['Chip'] ?? UlcChip.unknown.inFile),
      // `wiped` is not passed: the loop above appended exactly one nonce per
      // state from 0 to `wiped`, so the list length carries it. The range check
      // on `wiped` stays - it is what classifies a damaged file.
      nonces: nonces,
    );

    // Reported with the parsed file rather than instead of it, so a page can
    // name the card and say how far it got. No detail: nothing failed.
    if (!challenges.isComplete) {
      return (
        challenges: challenges,
        problem: UlcChallengeProblem.incomplete,
        detail: null,
      );
    }
    return (challenges: challenges, problem: null, detail: null);
  }
}

/// Writes `.ulc_restore/<UID>.nfc`, the file the firmware reads a recovered key
/// back out of.
class UlcRestoreFile {
  const UlcRestoreFile._();

  static const filetype = 'Flipper Ultralight-C key restore';
  static const version = 1;

  static String pathFor(List<int> uid) =>
      '$ulcRestoreDir/${hexCompact(uid)}$ulcFileExtension';

  /// Renders the file for [key], recovered from the card with [uid].
  ///
  /// The field order is the firmware's reader's, not a preference: it scans
  /// forward for each key in turn - header, `UID len`, `UID`, `Key` - so a field
  /// written out of order reads as absent, and the user is told their restore
  /// file is damaged.
  ///
  /// Refuses an all-zero key, which is the one wrong answer a card cannot
  /// refute. The attack leaves all four key pages zeroed, so writing zeros and
  /// authenticating with them *succeeds* - and the firmware would then delete
  /// the challenge file as though the real key had come home. The firmware
  /// refuses it on its side too; this is the near end of the same guard, because
  /// a file written here and refused there reads to the user as a bug in the app
  /// that wrote it.
  static String render({required List<int> uid, required List<int> key}) {
    if (!ulcUidLengths.contains(uid.length)) {
      throw ArgumentError.value(
        uid.length,
        'uid.length',
        'not a card UID length',
      );
    }
    if (key.length != ulcKeyBytes) {
      throw ArgumentError.value(key.length, 'key.length', 'not a 2TDEA key');
    }
    if (key.every((byte) => byte == 0)) {
      throw ArgumentError.value(
        'all zero',
        'key',
        'an erased card accepts and proves a zero key, so writing one would '
            'delete the challenges that are the only way to the real one',
      );
    }
    final buffer = StringBuffer()
      ..writeln('Filetype: $filetype')
      ..writeln('Version: $version')
      ..writeln(
        '# Recovered by qUnleashed. The firmware writes this key onto the card,',
      )
      ..writeln(
        '# proves it with an authentication, and only then deletes this file',
      )
      ..writeln('# and the challenges it was cracked from.')
      ..writeln('UID len: ${uid.length}')
      ..writeln('UID: ${hexSpaced(uid)}')
      ..writeln('Key: ${hexSpaced(key)}');
    return buffer.toString();
  }
}

/// A FlipperFormat file reduced to its three kinds of value.
///
/// One pass, order-independent, last-one-wins. The firmware's own reader scans
/// forward and would take the *first*, but a file with a duplicated key is
/// hand-edited either way and this app only reads - it is the writer that has to
/// match the firmware, not this.
typedef _Fields = ({
  String? header,
  int? version,
  Map<String, int> numbers,
  Map<String, List<int>> hex,
});

_Fields _parseFields(String text) {
  String? header;
  int? version;
  final numbers = <String, int>{};
  final hex = <String, List<int>>{};

  for (final raw in const LineSplitter().convert(text)) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    final colon = line.indexOf(':');
    if (colon <= 0) continue;
    final key = line.substring(0, colon).trim();
    final value = line.substring(colon + 1).trim();

    if (key == 'Filetype') {
      header = value;
      continue;
    }
    if (key == 'Version') {
      version = int.tryParse(value);
      continue;
    }
    // Recorded as whichever it parses as, and in both maps when it parses as
    // both. The two cannot be told apart by key name without this file knowing
    // every key the firmware might ever add, and some values genuinely are
    // both: `UID len: 7` is a number, and `04` would be a one-byte hex value
    // as readily as the number 4. Letting each reader ask for the shape it
    // needs is cheaper than guessing here, and no caller asks for the same key
    // twice.
    final bytes = _tryHexBytes(value);
    if (bytes != null) hex[key] = bytes;
    final number = int.tryParse(value);
    if (number != null) numbers[key] = number;
  }

  return (header: header, version: version, numbers: numbers, hex: hex);
}

/// `04 15 91 0A` to bytes, or null when [value] is not that shape.
List<int>? _tryHexBytes(String value) {
  final pieces = value.split(_whitespace).where((p) => p.isNotEmpty);
  if (pieces.isEmpty) return null;
  final bytes = <int>[];
  for (final piece in pieces) {
    if (piece.length != 2) return null;
    final byte = int.tryParse(piece, radix: 16);
    if (byte == null) return null;
    bytes.add(byte);
  }
  return bytes;
}

/// Bytes as unspaced upper-case hex: the form the file names use, and the form
/// the firmware's `keys_dict` holds a key in - so it is also what
/// `KeyDictStorage` deduplicates on, and the one spelling of a key in this
/// feature.
String hexCompact(List<int> bytes) => _hex(bytes, '');

/// The separator in a FlipperFormat hex value, compiled once rather than once
/// per field of every file read.
final _whitespace = RegExp(r'\s+');

/// Bytes as space-separated upper-case hex: the form FlipperFormat values use.
String hexSpaced(List<int> bytes) => _hex(bytes, ' ');

/// The two above, which differ only in the separator.
String _hex(List<int> bytes, String separator) => bytes
    .map((b) => b.toRadixString(16).toUpperCase().padLeft(2, '0'))
    .join(separator);
