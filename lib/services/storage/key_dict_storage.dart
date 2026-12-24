// Read-modify-write of a Flipper key dictionary, with deduplication against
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

import '../../components/path.dart' show basename;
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
  /// would leave the superset behind rather than nothing. The Key Dictionaries
  /// page writes that way (`FlipperKeyDictDevice.replace`), on the firmware's
  /// rename removing an existing target first (`storage_common_rename`); this
  /// class has not been moved over, which would be a task of its own.
  ///
  /// A copy still here when [KeyDictStorage.upload] starts is not clutter: it
  /// is the evidence that a previous write failed after the firmware had
  /// already truncated the dictionary, so it is read back in and merged rather
  /// than overwritten. See `_absorbBackup`. The Key Dictionaries page reads it
  /// the same way, and deletes it once a save of its own has landed.
  String backup,

  /// Hex characters in one key of this dictionary: 12 for MIFARE Classic's
  /// 6-byte keys, 32 for the 16-byte keys of Ultralight-C, MIFARE Plus and
  /// Ultralight AES, 8 for a T5577 password.
  ///
  /// Used to decide what counts as a key of this dictionary. Four dictionaries
  /// live in the same folder with the same extension, and a 12-character
  /// line in the Ultralight-C file would otherwise be deduplicated against and
  /// counted as a key the card might accept. Entry at a time, per
  /// `docs/adr/0005-tolerant-decoding.md`, with one log line that counts what
  /// was skipped and gives its width, never its text.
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

/// MIFARE Plus's pair: 16-byte AES-128 keys (`MF_PLUS_KEY_SIZE`).
///
/// This and the two below are edited by the Key Dictionaries page only. No
/// recovery tool writes them, so their [KeyDictPaths.backup] is looked for and
/// never made.
const mfPlusKeyDict = (
  user: '/ext/nfc/assets/mf_plus_dict_user.nfc',
  system: '/ext/nfc/assets/mf_plus_dict.nfc',
  backup: '/ext/nfc/assets/mf_plus_dict_user.nfc.bak',
  keyChars: 32,
);

/// Ultralight AES's pair: 16-byte AES-128 keys.
const mfUltralightAesKeyDict = (
  user: '/ext/nfc/assets/mf_ultralight_aes_dict_user.nfc',
  system: '/ext/nfc/assets/mf_ultralight_aes_dict.nfc',
  backup: '/ext/nfc/assets/mf_ultralight_aes_dict_user.nfc.bak',
  keyChars: 32,
);

/// The T5577 passwords: one 32-bit word per line (`T5577_DICT_KEY_SIZE`),
/// read with the same `keys_dict` reader as the NFC dictionaries.
const t5577KeyDict = (
  user: '/ext/lfrfid/assets/t5577_dict_user.lfrfid',
  system: '/ext/lfrfid/assets/t5577_dict.lfrfid',
  backup: '/ext/lfrfid/assets/t5577_dict_user.lfrfid.bak',
  keyChars: 8,
);

/// Every dictionary the Key Dictionaries tool edits, for a feature that needs
/// only to know whether a file is one: Files, which opens those in that tool
/// rather than as text. `test/key_dict_kinds_test.dart` holds this to the
/// tool's own list.
const keyDictPaths = [
  mfClassicKeyDict,
  mfPlusKeyDict,
  mfUltralightCKeyDict,
  mfUltralightAesKeyDict,
  t5577KeyDict,
];

/// The dictionary of [keyDictPaths] that [path] is the user or the system
/// file of, and whether it is the system one; null for any other file. By
/// the whole path, compared without case, as the card's FAT matches it.
///
/// The one matcher for both questions - whether Files opens a file in the
/// tool, and which dictionary the tool then shows - so the two cannot
/// disagree about a file.
({KeyDictPaths paths, bool system})? keyDictFileOf(String path) {
  final asked = path.toLowerCase();
  for (final paths in keyDictPaths) {
    if (paths.user.toLowerCase() == asked) return (paths: paths, system: false);
    if (paths.system.toLowerCase() == asked) {
      return (paths: paths, system: true);
    }
  }
  return null;
}

bool isKeyDictFile(String path) => keyDictFileOf(path) != null;

/// What happened to the copy of the user dictionary a write was replacing.
///
/// One value rather than two booleans: they were mutually exclusive by
/// construction, so between them they spelled three states and a fourth that
/// could not happen - and both callers already read them as a three-way choice.
enum KeyDictBackup {
  /// No copy is on the card: either there was nothing to lose, or the write
  /// landed and the copy has been cleared.
  none,

  /// A copy is on the card. Either the write did not finish, or it did and only
  /// the cleanup delete failed - which are not told apart on purpose, because
  /// the question this answers is "is there a copy", and a copy nobody needs
  /// costs nothing to be told about.
  kept,

  /// The copy could not be made, so the overwrite went ahead with nothing
  /// standing behind it. The worse state and the one worth saying loudest: if
  /// the write then fails, the firmware has already truncated the file and there
  /// is no copy anywhere. "Tap Retry" and "stop and check the card" are
  /// different instructions.
  failed,
}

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

  /// Whether [load] has run.
  ///
  /// Private, because "read the file once" is this class's invariant and not a
  /// rule for its callers to remember. One of the two was branching on a public
  /// getter and the other was not, which is how a second `load()` came to
  /// double the lines it wrote back.
  bool _loaded = false;

  /// Reads the dictionary, the system dictionary and any copy beside them.
  ///
  /// Idempotent: a second call returns without touching the device. An instance
  /// is one snapshot of one file, and what it holds after a failed write is the
  /// superset that repairs it - re-reading would replace that with the
  /// truncation. A caller that wants a fresh snapshot builds a fresh instance.
  Future<void> load() async {
    if (_loaded) return;
    // The user dict is read-modify-written by upload(): load() keeps its lines
    // and upload() writes them back with the new keys appended. So a *real*
    // read failure here must abort the run — proceeding with a truncated set
    // would erase the user's saved keys. Only a genuinely missing file counts
    // as "empty".
    // All three at once: the files are independent, and the stock MIFARE
    // dictionary alone is several chunked reads. Only the user read can fail
    // the run - the system dict is read-only, for duplicate detection, so a
    // transient failure there degrades dedup rather than failing the whole run,
    // and `_loadDict` has already turned it into an empty list by the time this
    // await returns.
    // Started together, awaited in order. Not `.wait`: that wraps whatever a
    // future throws in a `ParallelWaitError`, and the user read's exception is
    // the one the caller classifies - a missing file is an empty dictionary and
    // anything else must abort the run. Starting them before the first await is
    // what overlaps them; the later awaits are already finished by the time
    // they are reached.
    final userRead = _loadDict(paths.user, abortOnReadError: true);
    final systemRead = _loadDict(paths.system, abortOnReadError: false);
    final copyRead = _loadDict(paths.backup, abortOnReadError: false);
    final userDict = await userRead;
    final systemDict = await systemRead;
    // Assigned, not appended. The early return above is what makes this safe
    // to write as an assignment, and together they are the invariant: one
    // instance, one snapshot. Appending was how a second `load()` wrote every
    // line twice and doubled the user's dictionary geometrically - 1000 keys,
    // then 2001, then 4003.
    _userLines
      ..clear()
      ..addAll(userDict.lines);
    _userDict
      ..clear()
      ..addAll(userDict.keys);
    _flipperKeys
      ..clear()
      ..addAll(systemDict.keys);
    _absorbBackup(await copyRead);
    _loaded = true;
  }

  /// Where the copy of the previous dictionary stands, as of the last [upload].
  ///
  /// Both callers show this: a dictionary built up over months is worth more
  /// than one run's keys, and the copy is the only way back to it.
  KeyDictBackup get backup => _backup;
  KeyDictBackup _backup = KeyDictBackup.none;

  /// Whether a copy is on the card that this run did not write, so [upload]
  /// must not overwrite it.
  ///
  /// It may still be deleted: once the write lands, the lines it held went to
  /// the card with it, so [upload] clears it like any other - but only when
  /// [_copyKnown], because a copy nothing could read is not one the write can
  /// have carried.
  ///
  /// True when [load] read one, and also when it could not tell: a copy it
  /// failed to *read* is still a copy, and treating that as absence is how the
  /// sequence `_absorbBackup` exists to stop gets reached through a transient
  /// error instead.
  bool _copyStanding = false;

  /// Whether what the copy holds is known: [load] read it, or [upload] wrote
  /// it, which is the common path. A copy that
  /// could not be read is left alone rather than cleaned up, because the write
  /// below cannot be carrying lines nobody could read.
  bool _copyKnown = false;

  /// Whether [load] put back lines a previous attempt's failed write had
  /// dropped. See `_absorbBackup`.
  bool _repairedFromBackup = false;

  Future<List<String>> upload() async {
    // Reset per attempt: the Retry button makes a second upload() reachable,
    // and a value left over from an earlier one would point the next failure at
    // a copy this attempt never made.
    _backup = KeyDictBackup.none;

    // The write-back is the lines that were read plus the keys that are new, so
    // an empty delta means the file would be rewritten byte for byte - skip it
    // (no pointless device write, and no spurious write error on a run that
    // found nothing new). Not skipped when `load` put something back from the
    // copy, because then the file on the card is the thing that is wrong.
    final added = _userKeys.where((key) => !_userDict.contains(key)).toList();
    if (added.isEmpty && !_repairedFromBackup) return added;

    if (_copyStanding) {
      // A copy is already standing behind this write, and it is the older and
      // therefore richer one. Overwriting it with what was just read would
      // replace the only record of a failed attempt's keys with a copy of the
      // truncated file - which is how this class used to lose a dictionary
      // across two attempts.
      _backup = KeyDictBackup.kept;
    } else if (_userLines.isNotEmpty) {
      // Copy what is there before overwriting it. The firmware opens the target
      // with CREATE_ALWAYS, so the write's first frame truncates the file - and
      // a write that then fails on a frame the one-shot restart cannot recover
      // leaves the user with neither their old keys nor the new ones. Only
      // worth doing when there is something to lose.
      try {
        await _writer(paths.backup, utf8.encode('${_userLines.join('\n')}\n'));
        _backup = KeyDictBackup.kept;
        _copyKnown = true;
      } catch (e) {
        // Best-effort: a device that will not take the copy is unlikely to take
        // the write either, and failing here would turn a recoverable run into
        // a lost one for the sake of a precaution.
        _backup = KeyDictBackup.failed;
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
    // The repair is on the card now, so the next write has nothing to force.
    // Left set, it made a later retry that adds nothing rewrite the whole
    // dictionary - the opposite of what the empty-delta skip above is for.
    _repairedFromBackup = false;

    // The write landed, so the copy is only clutter now - including one this
    // attempt did not make, because the write above carried its lines too.
    // Only when what it held is known: a copy that could not be read is not
    // one the write can have carried, so it is left where it is. Cleared only
    // once the delete returns, because a copy still on the card is better
    // described as kept than as gone.
    if (_backup == KeyDictBackup.kept && _copyKnown) {
      try {
        await _deleter(paths.backup);
        _backup = KeyDictBackup.none;
        _copyStanding = false;
      } catch (e) {
        LogService.warn('[KeyDict] ${paths.backup} cleanup failed: $e');
      }
    }
    return added;
  }

  /// Folds the copy a previous [upload] left behind into the write-back.
  ///
  /// The sequence this exists for: an attempt writes the copy, then its write of
  /// the dictionary fails partway, leaving the dictionary truncated to whichever
  /// frames landed. The next [load] reads that truncated file. Without this,
  /// that truncation is simply what the dictionary now is - and worse, the copy
  /// holding the missing keys is overwritten with the truncated set and then
  /// deleted on the way out, so the second attempt reports success and the keys
  /// are gone with no error shown at any point.
  ///
  /// Merged rather than refused, because the copy is by construction an earlier
  /// copy of this same file: every line in it either is already here or belongs
  /// here.
  ///
  /// In [load] rather than in [upload], which is the honest statement of the
  /// invariant: the dictionary is a line list kept in two slots, and loading it
  /// means reading both and taking the union. It also keeps [upload] a pure
  /// write, so a read failure cannot be reported to a user as "the dictionary
  /// write did not land".
  void _absorbBackup(_DictLines copy) {
    switch (copy.read) {
      case _Read.absent:
        return;
      case _Read.failed:
        // A copy that cannot be read is still a copy. Standing, so the write
        // does not overwrite it, and not known, so the write does not delete
        // it either - the alternative is replacing the only record of a failed
        // attempt's keys with a copy of the truncated file, which is the bug
        // this whole function is about, reached through a transient error.
        LogService.warn(
          '[KeyDict] ${paths.backup} exists and could not be read; leaving it '
          'alone and not deduplicating against it',
        );
        _copyStanding = true;
        return;
      case _Read.ok:
        // An empty copy holds nothing, so it is not one: treating it as
        // standing would stop a real copy being written over it.
        if (copy.lines.isEmpty) return;
        break;
    }
    _copyStanding = true;
    _copyKnown = true;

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
    if (missing.isEmpty) return;

    _repairedFromBackup = true;
    // In front of what was just read: the copy is the older file, and its lines
    // came before anything a later attempt appended.
    _userLines.insertAll(0, missing);
    _userDict.addAll(missingKeys);
    LogService.warn(
      '[KeyDict] ${paths.user}: put back ${missing.length} line(s) from '
      '${paths.backup}, left behind by a write that did not finish',
    );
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
  ///
  /// The user's own keys first. A check stops at the first key that matches,
  /// and every key a run recovers is saved to the user dictionary - so on the
  /// next run, those are the keys most nonces open with. Behind the stock list
  /// each one cost a scan of some four thousand keys first, on the UI isolate.
  Iterable<String> get knownKeys => {..._userDict, ..._flipperKeys};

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
      final skippedLengths = <int>[];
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
        // '#' is the comment character the firmware's own reader uses
        // (lib/toolbox/keys_dict.c) and the one every shipped dictionary is
        // written with - the stock MIFARE Classic file opens with 415 of them.
        // Only '/' was skipped here, which matches nothing in any real
        // dictionary, so all 415 fell through to the width check below and a
        // healthy stock file was reported as 415 lines that are not keys, on
        // every run. '/' is kept as well: it costs one comparison and a user
        // who has hand-commented a line that way should not lose it.
        if (line.startsWith('#') || line.startsWith('/')) continue;
        // Upper-cased to match what the caller's formatter produces: a
        // lowercase entry left as read would be matched as known by nothing,
        // while registerKey's exact-string compare called the same key new -
        // reporting it both ways and writing a second, differently-cased copy
        // back to the card.
        final key = line.toUpperCase();
        if (key.length == paths.keyChars) {
          keys.add(key);
        } else {
          skippedLengths.add(line.length);
        }
      }
      if (skippedLengths.isNotEmpty) {
        // One line per dictionary read, counting them all and giving the width
        // of the first five. A line of the wrong width is either a key of
        // another protocol in the wrong file or an edit that lost a character,
        // and the width says which: in the MIFARE Classic file 32 is the first
        // and 11 the second. They are skipped for deduplication only - the
        // write-back still carries them.
        //
        // The width and never the line. This is sent, and a key short of one
        // character is a couple of hundred guesses from being the key, while
        // `diagnosticsShareSubtitle` tells the user that keys are never sent.
        //
        // The dictionary's name without its extension, because with one the
        // scrubber takes it for the user's own file, and which dictionary it
        // is says whether the line came with the firmware or with an edit.
        final name = basename(path).replaceFirst('.nfc', '');
        LogService.caught(
          '[KeyDict] $name: ${skippedLengths.length} line(s) are not '
          '${paths.keyChars} hex characters and are not treated as keys, '
          'the first of length ${skippedLengths.take(5).join(', ')}',
        );
      }
      return (keys: keys, lines: lines, read: _Read.ok);
    } on FlipperRpcStorageNotExistException {
      // No such file yet — a legitimately empty dictionary (e.g. first run).
      return _absentDict;
    } catch (e) {
      // A real read failure. For the user dict this must abort the run so
      // upload() can't overwrite it with a partial set; the system dict is
      // best-effort and degrades to empty.
      if (abortOnReadError) rethrow;
      LogService.error('[KeyDict] optional dict $path load failed: $e');
      return _failedDict;
    }
  }
}

/// Whether a dictionary slot was read, is not there, or could not be read.
///
/// Three states, not two: `absent` and `failed` used to share one sentinel, and
/// for the backup slot that difference decides whether a copy of the user's
/// keys is overwritten. ADR 0009 - absence is null, and a sentinel standing for
/// two states is the legacy shape not to imitate.
enum _Read { ok, absent, failed }

/// One dictionary read: the keys to deduplicate against, and every line to
/// write back.
///
/// Two lists rather than one filtered twice, because the two have different
/// jobs: [keys] is normalised and holds only what can be a key of this
/// dictionary, while [lines] is what was in the file, as written, in order.
typedef _DictLines = ({List<String> keys, List<String> lines, _Read read});

const _DictLines _absentDict = (
  keys: <String>[],
  lines: <String>[],
  read: _Read.absent,
);

const _DictLines _failedDict = (
  keys: <String>[],
  lines: <String>[],
  read: _Read.failed,
);
