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
// What moved with it: nothing about the mechanism. What is new is that the
// dictionary is named by the caller rather than baked in, and that a line whose
// width is not this dictionary's is skipped rather than loaded - see
// [KeyDictPaths.keyChars].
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
  /// write-back set is seeded from the dictionary and only ever grows, so a
  /// crash between deleting the dictionary and renaming the temp file over it
  /// would leave the superset behind rather than nothing. It is not the shape
  /// used because the firmware's rename has not been tried against an existing
  /// target from this app, and a copy needs nothing tried. Worth revisiting
  /// with a device in hand.
  String backup,

  /// Hex characters in one key of this dictionary: 12 for MIFARE Classic's
  /// 6-byte keys, 32 for Ultralight-C's 16-byte 2TDEA keys.
  ///
  /// Used to skip a line that cannot be a key of this dictionary rather than
  /// load it. Two dictionaries now live in the same folder with the same
  /// extension, and a 12-character line in the Ultralight-C file would
  /// otherwise be deduplicated against, written back, and counted as a key the
  /// card might accept. Entry at a time with a line naming what was skipped,
  /// per `docs/adr/0005-tolerant-decoding.md`.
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
  // The write-back set for the user dict (seeded from it, then extended with new
  // keys). A Set so a key recovered from several sectors in one run - or already
  // duplicated in the loaded dict - is written once. Insertion order preserved.
  final Set<String> _userKeys = {};

  Future<void> load() async {
    // The user dict is read-modify-written by upload(): load() seeds _userKeys
    // from it and upload() writes the whole set back. So a *real* read failure
    // here must abort the run — proceeding with a truncated set would erase the
    // user's saved keys. Only a genuinely missing file counts as "empty".
    final foundedUserDict = await _loadDict(paths.user, abortOnReadError: true);
    _userDict.addAll(foundedUserDict);
    _userKeys.addAll(foundedUserDict);
    // The system dict is read-only (duplicate detection only), so a transient
    // failure degrades dedup rather than failing the whole run.
    final foundedDict = await _loadDict(paths.system, abortOnReadError: false);
    _flipperKeys.addAll(foundedDict);
  }

  /// True when [upload] overwrote the user dictionary and left a copy of the
  /// previous contents behind, because the write did not finish.
  ///
  /// The caller shows this: a dictionary built up over months is worth more
  /// than one run's keys, and the copy is the only way back to it.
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

  Future<List<String>> upload() async {
    // _userKeys is seeded from the user dict and only grows, so an empty delta
    // means the dict is unchanged - skip the write-back entirely (no pointless
    // device write, and no spurious write error on a run that found nothing new).
    // Reset per attempt: the Retry button makes a second upload() reachable,
    // and a flag left true by an earlier run would point the next failure at a
    // copy this run never made.
    _backupKept = false;
    _backupFailed = false;
    final added = _userKeys.where((key) => !_userDict.contains(key)).toList();
    if (added.isEmpty) return added;

    // Copy what is there before overwriting it. The firmware opens the target
    // with CREATE_ALWAYS, so the write's first frame truncates the file - and a
    // write that then fails on a frame the one-shot restart cannot recover
    // leaves the user with neither their old keys nor the new ones. Only worth
    // doing when there is something to lose.
    if (_userDict.isNotEmpty) {
      try {
        await _writer(paths.backup, utf8.encode('${_userDict.join('\n')}\n'));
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
    await _writer(paths.user, utf8.encode('${_userKeys.join('\n')}\n'));

    // The write landed, so the card now holds these keys - fold them into the
    // loaded set. Without this a second upload() rewrites the whole dictionary
    // and reports the same keys as newly added a second time; the Retry button
    // makes that second call reachable.
    _userDict.addAll(added);

    // The write landed, so the copy is only clutter now. Cleared only once the
    // delete returns: a copy still on the card is better described as kept than
    // as gone.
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

  /// Every key the device already holds, user dictionary and stock alike.
  ///
  /// The set a nonce is tried against before it is attacked - both dictionaries,
  /// because a key being stock rather than the user's own makes no difference to
  /// whether cracking it again is wasted work.
  Iterable<String> get knownKeys => {..._flipperKeys, ..._userDict};

  /// Registers a newly recovered [key], folding it into the user-dict write-back
  /// set only when it's new to both the user and system dictionaries. Returns
  /// whether it was new - so the caller can tag the result during the run rather
  /// than waiting for the end-of-run set.
  bool registerKey(String key) {
    final isNew = !_flipperKeys.contains(key) && !_userDict.contains(key);
    if (isNew) _userKeys.add(key);
    return isNew;
  }

  Future<List<String>> _loadDict(
    String path, {
    required bool abortOnReadError,
  }) async {
    try {
      final bytes = await _reader(path);
      final lines = const Utf8Decoder()
          .convert(bytes)
          .split('\n')
          // Normalised because a dictionary is a text file people edit. CRLF
          // leaves a trailing \r, which makes every entry one character too
          // long and silently disqualifies the whole file from both the
          // known-key check and the width check below. And the case has to
          // match what the caller's formatter produces: the filter accepts
          // either case, so a lowercase entry would be matched as known while
          // registerKey's exact-string compare called the same key new -
          // reporting it both ways and writing a second, differently-cased copy
          // back to the card.
          .map((line) => line.trim().toUpperCase())
          .where((line) => !line.startsWith('/') && line.isNotEmpty);

      final keys = <String>[];
      final skipped = <String>[];
      for (final line in lines) {
        if (line.length == paths.keyChars) {
          keys.add(line);
        } else {
          skipped.add(line);
        }
      }
      if (skipped.isNotEmpty) {
        // Named, not counted. A line of the wrong width in a dictionary is
        // either a key of another protocol in the wrong file or an edit that
        // lost a character, and which one it is cannot be told from a number.
        LogService.caught(
          '[KeyDict] $path: skipped ${skipped.length} line(s) that are not '
          '${paths.keyChars} hex characters: ${skipped.take(5).join(', ')}',
        );
      }
      return keys;
    } on FlipperRpcStorageNotExistException {
      // No such file yet — a legitimately empty dictionary (e.g. first run).
      return const [];
    } catch (e) {
      // A real read failure. For the user dict this must abort the run so
      // upload() can't overwrite it with a partial set; the system dict is
      // best-effort and degrades to empty.
      if (abortOnReadError) rethrow;
      LogService.error('[KeyDict] optional dict $path load failed: $e');
      return const [];
    }
  }
}
