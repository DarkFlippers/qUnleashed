// Read-modify-write of a Flipper NFC key dictionary, with deduplication against
// the stock dictionary beside it and a copy kept while the write is in flight.
//
// Outside any feature folder on purpose. It lived in `pages/tools/mifare/` for
// as long as MIFARE Classic recovery was the only caller, and then Ultralight-C
// recovery needed the same read-modify-write against a different pair of files -
// the same path `lib/services/native.dart` took, and for the same reason: a
// second caller importing it out of a sibling tool's folder is how a file's own
// prose comes to describe half of its callers.
//
// What is new is that the dictionary is named by the caller rather than baked
// in, that a line whose width is not this dictionary's is skipped for the
// purpose of deduplication - see [KeyDictPaths.keyChars] - and that the
// write-back is built from the lines that were read rather than from the keys
// that were parsed out of them, so a line this class does not understand
// survives the round trip instead of being deleted from the card.
import 'dart:convert';

import 'package:flipperlib/flipperlib.dart';

import '../logging.dart';

/// Which dictionary to work on.
///
/// A record rather than three loose constants, because the three paths are only
/// correct together: a [backup] pointing at another dictionary's file would
/// overwrite that one, and a [system] belonging to a different protocol would
/// dedup recovered keys against keys that cannot apply to the card.
typedef KeyDictPaths = ({
  /// The dictionary this reads, extends and writes back.
  String user,

  /// The stock dictionary, read only, for deduplication. A key being stock
  /// rather than the user's own makes no difference to whether saving it again
  /// is pointless.
  String system,

  /// Where [KeyDictStorage.upload] copies the user dictionary before
  /// overwriting it.
  ///
  /// A copy alongside, not a temp-and-rename. Temp-and-rename would in fact be
  /// safe here, and cheaper - one dictionary-sized write instead of two: what
  /// `upload` writes is a strict superset of what is on the card, because the
  /// write-back is the lines that were read plus the keys that are new, so a
  /// crash between deleting the dictionary and renaming the temp file over it
  /// would leave the superset behind rather than nothing. It is not the shape
  /// used because the firmware's rename has not been tried against an existing
  /// target from this app, and a copy needs nothing tried. Worth revisiting
  /// with a device in hand.
  ///
  /// A copy still here when [KeyDictStorage.upload] starts is not clutter: it
  /// is the evidence that a previous write failed after the firmware had
  /// already truncated the dictionary, so it is read back in and merged rather
  /// than overwritten. See `_absorbBackup`.
  String backup,

  /// Hex characters in one key of this dictionary: 12 for MIFARE Classic's
  /// 6-byte keys, 32 for Ultralight-C's 16-byte 2TDEA keys.
  ///
  /// Used to decide what counts as a key of this dictionary. Two dictionaries
  /// now live in the same folder with the same extension, and a 12-character
  /// line in the Ultralight-C file would otherwise be deduplicated against and
  /// counted as a key the card might accept. Entry at a time with a line naming
  /// what was skipped, per `docs/adr/0005-tolerant-decoding.md`.
  ///
  /// Skipped for *deduplication*, not dropped: the line is still written back,
  /// verbatim and in place. The two things a wrong-width line can be are
  /// another protocol's key in the wrong file and an edit that lost a
  /// character - and deleting the second one destroys the only evidence of the
  /// typo it reports. [KeyDictStorage.registerKey] applies the same width rule
  /// at the other end, so a key of the wrong width cannot be added either.
  int keyChars,
});

/// MIFARE Classic's pair, which the firmware calls `mf_classic_dict*`.
const mfClassicKeyDict = (
  user: '/ext/nfc/assets/mf_classic_dict_user.nfc',
  system: '/ext/nfc/assets/mf_classic_dict.nfc',
  backup: '/ext/nfc/assets/mf_classic_dict_user.nfc.bak',
  keyChars: 12,
);

/// Ultralight-C's pair. 16-byte 2TDEA keys, stored in authentication order -
/// which is not the order the card's own key pages hold them in; see
/// `mf_ultralight_3des_key_swap_order()` in the firmware.
const mfUltralightCKeyDict = (
  user: '/ext/nfc/assets/mf_ultralight_c_dict_user.nfc',
  system: '/ext/nfc/assets/mf_ultralight_c_dict.nfc',
  backup: '/ext/nfc/assets/mf_ultralight_c_dict_user.nfc.bak',
  keyChars: 32,
);

typedef DictReader = Future<List<int>> Function(String path);
typedef DictWriter = Future<void> Function(String path, List<int> data);
typedef DictDeleter = Future<void> Function(String path);

class KeyDictStorage {
  /// Reads and writes the [paths] dictionary on the device.
  ///
  /// No task declared here: every caller is already inside one - the recovery
  /// run - and these calls inherit its binding, so one declared here would
  /// bind the same session a second time and say nothing extra.
  KeyDictStorage(FlipperClient client, this.paths)
    : _reader = ((path) =>
          client.storageReadChunked(path, timeout: const Duration(minutes: 5))),
      _writer = ((path, data) => client.storageWriteChunked(path, data)),
      _deleter = ((path) =>
          client.storageDelete(DeleteRequest(path: path)).then((_) {}));

  /// Test seam: inject the device read/write directly instead of a FlipperClient.
  KeyDictStorage.withSeams({
    required this.paths,
    required this._reader,
    required this._writer,
    DictDeleter? deleter,
  }) : _deleter = deleter ?? _noDelete;

  static Future<void> _noDelete(String path) async {}

  final KeyDictPaths paths;
  final DictReader _reader;
  final DictWriter _writer;
  final DictDeleter _deleter;
  final Set<String> _flipperKeys = {};
  final Set<String> _userDict = {};
  // Every line of the user dict as it was read, in order and as spelled -
  // keys, comments, and lines that are neither. The write-back is this plus
  // whatever is new, which is what makes upload() a superset of the file it
  // replaces rather than a re-rendering of the keys it recognised.
  final List<String> _userLines = [];
  // Keys registered during this run. A Set so one key recovered more than once
  // in a run - the same MIFARE Classic key on several sectors, the same
  // Ultralight-C key from a second card - is written once. Insertion order
  // preserved.
  final Set<String> _userKeys = {};

  Future<void> load() async {
    // The user dict is read-modify-written by upload(): load() keeps its lines
    // and upload() writes them back with the new keys appended. So a *real*
    // read failure here must abort the run — proceeding with a truncated set
    // would erase the user's saved keys. Only a genuinely missing file counts
    // as "empty".
    // Both at once: the two files are independent, and the stock MIFARE
    // dictionary alone is several chunked reads. Only the user read can fail
    // the run - the system dict is read-only, for duplicate detection, so a
    // transient failure there degrades dedup rather than failing the whole run,
    // and `_loadDict` has already turned it into an empty list by the time this
    // await returns.
    // Started together, awaited in order. Not `.wait`: that wraps whatever a
    // future throws in a `ParallelWaitError`, and the user read's exception is
    // the one the caller classifies - a missing file is an empty dictionary and
    // anything else must abort the run. Starting both before the first await is
    // what overlaps them; the second await is already finished by the time it
    // is reached.
    final userRead = _loadDict(paths.user, abortOnReadError: true);
    final systemRead = _loadDict(paths.system, abortOnReadError: false);
    final userDict = await userRead;
    final systemDict = await systemRead;
    _userDict.addAll(userDict.keys);
    _userLines.addAll(userDict.lines);
    _flipperKeys.addAll(systemDict.keys);
  }

  /// True when [upload] left a copy of the user dictionary's previous contents
  /// behind: either because the write did not finish, or because it did and
  /// only the cleanup delete failed.
  ///
  /// Those two are not distinguished on purpose - from the user's side the
  /// question the flag answers is "is there a copy on the card", and a copy
  /// nobody needs costs nothing to be told about.
  ///
  /// Both callers show this ([KeyDictStorage] has two): a dictionary built up
  /// over months is worth more than one run's keys, and the copy is the only
  /// way back to it.
  bool get backupKept => _backupKept;
  bool _backupKept = false;

  /// True when the copy could not be made, so the overwrite went ahead with
  /// nothing standing behind it.
  ///
  /// The worse of the two states and the one worth saying loudest: if the write
  /// then fails, the firmware has already truncated the file and there is no
  /// copy anywhere. "Tap Retry" and "stop and check the card" are different
  /// instructions.
  bool get backupFailed => _backupFailed;
  bool _backupFailed = false;

  /// Whether this attempt put back lines that a previous attempt's failed write
  /// had dropped from the dictionary. See `_absorbBackup`.
  bool _repairedFromBackup = false;

  Future<List<String>> upload() async {
    // Reset per attempt: the Retry button makes a second upload() reachable,
    // and a flag left true by an earlier run would point the next failure at a
    // copy this run never made.
    _backupKept = false;
    _backupFailed = false;

    // Before deciding there is nothing to do: a copy still on the card is a
    // previous attempt's truncated write, so what load() read may be short of
    // what the user had.
    final standingCopy = await _absorbBackup();

    // The write-back is the lines that were read plus the keys that are new, so
    // an empty delta means the file would be rewritten byte for byte - skip it
    // (no pointless device write, and no spurious write error on a run that
    // found nothing new). Not skipped when the copy above put something back,
    // because then the file on the card is the thing that is wrong.
    final added = _userKeys.where((key) => !_userDict.contains(key)).toList();
    if (added.isEmpty && !_repairedFromBackup) return added;

    if (standingCopy) {
      // Already standing behind this write, and it is the older and therefore
      // richer copy. Overwriting it with what we just read would replace the
      // only record of the keys the failed attempt dropped with a copy of the
      // truncated file - which is the way this class used to lose a dictionary
      // across two attempts.
      _backupKept = true;
    } else if (_userLines.isNotEmpty) {
      // Copy what is there before overwriting it. The firmware opens the target
      // with CREATE_ALWAYS, so the write's first frame truncates the file - and
      // a write that then fails on a frame the one-shot restart cannot recover
      // leaves the user with neither their old keys nor the new ones. Only
      // worth doing when there is something to lose.
      try {
        await _writer(paths.backup, utf8.encode('${_userLines.join('\n')}\n'));
        _backupKept = true;
      } catch (e) {
        // Best-effort: a device that will not take the copy is unlikely to take
        // the write either, and failing here would turn a recoverable run into
        // a lost one for the sake of a precaution.
        _backupFailed = true;
        LogService.warn('[KeyDict] ${paths.user} backup failed: $e');
      }
    }

    // Let write failures propagate so the caller surfaces an error instead of
    // reporting a false "keys added" success - with the copy left in place.
    final lines = [..._userLines, ...added];
    await _writer(paths.user, utf8.encode('${lines.join('\n')}\n'));

    // The write landed, so the card now holds these keys - fold them into the
    // loaded set and the loaded lines. Without this a second upload() rewrites
    // the whole dictionary and reports the same keys as newly added a second
    // time; the Retry button makes that second call reachable.
    _userDict.addAll(added);
    _userLines
      ..clear()
      ..addAll(lines);

    // The write landed, so the copy is only clutter now - including a copy this
    // attempt did not make, because the write above carried its lines too.
    // Cleared only once the delete returns: a copy still on the card is better
    // described as kept than as gone.
    if (_backupKept) {
      try {
        await _deleter(paths.backup);
        _backupKept = false;
      } catch (e) {
        LogService.warn('[KeyDict] ${paths.backup} cleanup failed: $e');
      }
    }
    return added;
  }

  /// Reads the copy a previous [upload] left behind, if there is one, and folds
  /// any lines it holds that the dictionary no longer does into the write-back.
  /// Returns whether a copy is standing on the card.
  ///
  /// The sequence this exists for: an attempt writes the copy, then its write of
  /// the dictionary fails partway, leaving the dictionary truncated to whichever
  /// frames landed. The next attempt's [load] reads that truncated file. Without
  /// this, that truncation is simply what the dictionary now is - and worse, the
  /// copy holding the missing keys is overwritten with the truncated set and
  /// then deleted on the way out, so the second attempt reports success and the
  /// keys are gone with no error shown at any point.
  ///
  /// Merged rather than refused, because the copy is by construction an earlier
  /// copy of this same file: every line in it either is already here or belongs
  /// here. The cost is one device read on the one path where a dictionary is at
  /// risk.
  Future<bool> _absorbBackup() async {
    final copy = await _loadDict(paths.backup, abortOnReadError: false);
    if (copy.lines.isEmpty) return false;

    final seen = _userLines.map(_normalise).toSet();
    // One normalisation per line, kept beside it: the line as written is what
    // goes back into the file, and the normalised form answers both "already
    // here" and "is this a key of this dictionary".
    final missing = <String>[];
    final missingKeys = <String>[];
    for (final line in copy.lines) {
      final normalised = _normalise(line);
      if (!seen.add(normalised)) continue;
      missing.add(line);
      if (normalised.length == paths.keyChars) missingKeys.add(normalised);
    }
    if (missing.isNotEmpty) {
      _repairedFromBackup = true;
      // In front of what was just read: the copy is the older file, and its
      // lines came before anything a later attempt appended.
      _userLines.insertAll(0, missing);
      _userDict.addAll(missingKeys);
      LogService.warn(
        '[KeyDict] ${paths.user}: put back ${missing.length} line(s) from '
        '${paths.backup}, left behind by a write that did not finish',
      );
    }
    return true;
  }

  /// The form two spellings of one key have to share to count as the same key.
  static String _normalise(String line) => line.trim().toUpperCase();

  /// Every key the device already holds, user dictionary and stock alike.
  ///
  /// What a caller checks before spending time recovering a key - both
  /// dictionaries, because a key being stock rather than the user's own makes no
  /// difference to whether cracking it again is wasted work. Used by the MIFARE
  /// Classic caller, which can skip a sector's attack; the Ultralight-C caller
  /// learns its key and the card's identity at the same moment and has nothing
  /// to skip.
  Iterable<String> get knownKeys => {..._flipperKeys, ..._userDict};

  /// Registers a newly recovered [key], folding it into the user-dict write-back
  /// set only when it's new to both the user and system dictionaries. Returns
  /// whether it was new - so the caller can tag the result during the run rather
  /// than waiting for the end-of-run set.
  bool registerKey(String key) {
    // The same width rule `_loadDict` applies on the way in, applied on the way
    // out. Without it a key of another protocol's width is written to this
    // dictionary and then skipped by the next load - so it is reported as added,
    // takes up a line on the card, and is never deduplicated against again.
    if (key.length != paths.keyChars) {
      LogService.error(
        '[KeyDict] refusing a ${key.length}-character key for ${paths.user}, '
        'which holds ${paths.keyChars}-character keys',
      );
      return false;
    }
    final isNew = !_flipperKeys.contains(key) && !_userDict.contains(key);
    if (isNew) _userKeys.add(key);
    return isNew;
  }

  Future<_DictLines> _loadDict(
    String path, {
    required bool abortOnReadError,
  }) async {
    try {
      final bytes = await _reader(path);
      final keys = <String>[];
      final lines = <String>[];
      final skipped = <String>[];
      for (final raw in const Utf8Decoder().convert(bytes).split('\n')) {
        // Trimmed because a dictionary is a text file people edit. CRLF leaves
        // a trailing \r, which makes every entry one character too long and
        // silently disqualifies the whole file from both the known-key check
        // and the width check below.
        final line = raw.trim();
        if (line.isEmpty) continue;
        // Kept as written, so the write-back replaces the file with the file
        // rather than with a re-rendering of the keys in it.
        lines.add(line);
        if (line.startsWith('/')) continue;
        // Upper-cased to match what the caller's formatter produces: a
        // lowercase entry left as read would be matched as known by nothing,
        // while registerKey's exact-string compare called the same key new -
        // reporting it both ways and writing a second, differently-cased copy
        // back to the card.
        final key = line.toUpperCase();
        if (key.length == paths.keyChars) {
          keys.add(key);
        } else {
          skipped.add(line);
        }
      }
      if (skipped.isNotEmpty) {
        // One line per dictionary read, counting them all and naming the first
        // five. A line of the wrong width is either a key of another protocol
        // in the wrong file or an edit that lost a character, and which one it
        // is cannot be told from a number alone. They are skipped for
        // deduplication only - the write-back still carries them.
        LogService.caught(
          '[KeyDict] $path: ${skipped.length} line(s) are not '
          '${paths.keyChars} hex characters and are not treated as keys: '
          '${skipped.take(5).join(', ')}',
        );
      }
      return (keys: keys, lines: lines);
    } on FlipperRpcStorageNotExistException {
      // No such file yet — a legitimately empty dictionary (e.g. first run).
      return _noLines;
    } catch (e) {
      // A real read failure. For the user dict this must abort the run so
      // upload() can't overwrite it with a partial set; the system dict is
      // best-effort and degrades to empty.
      if (abortOnReadError) rethrow;
      LogService.error('[KeyDict] optional dict $path load failed: $e');
      return _noLines;
    }
  }
}

/// One dictionary read: the keys to deduplicate against, and every line to
/// write back.
///
/// Two lists rather than one filtered twice, because the two have different
/// jobs: [keys] is normalised and holds only what can be a key of this
/// dictionary, while [lines] is what was in the file, as written, in order.
typedef _DictLines = ({List<String> keys, List<String> lines});

const _DictLines _noLines = (keys: <String>[], lines: <String>[]);
