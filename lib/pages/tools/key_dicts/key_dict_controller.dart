// One key dictionary on the page: the user's list, which this edits, and the
// built-in list beside it, which it only reads.
//
// Every edit is saved, about a second after the last one, as one write of the
// whole file - the RPC storage write replaces a file whole and has no append or
// insert, so a delete or a move is a rewrite whatever happens. Uploads measured
// at about 3.2 KB/s over Bluetooth (0.16 s per 512-byte frame) make fifty
// MIFARE keys about a third of a second of upload - half a second with the MD5
// check and the rename - and each further 3 KB about a second more, so a burst
// of drags or deletes is collected into one write rather than paying that once
// per edit.
//
// The file can change on the Flipper while this page has it: the NFC and T5577
// apps add and delete keys, attacks and MFKey save what they find, and this
// app's recovery tools append to it. So every write is made only if the file's
// MD5 is still the one this page last read or wrote. A different one means the
// file changed - a key added, one deleted, the file removed - and writing would
// undo that; a password recovered off the air may not be capturable twice. The
// page reloads instead and says its changes were not saved. Merging the two was
// weighed and not done: a merge that guesses wrong loses a key just as surely,
// and the window is one burst of edits.
//
// A save whose rename went out and then failed, or whose answer was lost, can
// leave the file neither what was read nor what was written without anybody
// else touching it: the firmware's rename removes the dictionary and copies
// the new one onto it, and a copy that fails part-way leaves the file missing
// or cut short. The copy writes in order (`storage_common_copy`), so what it
// leaves is the first bytes of what was written - perhaps with a newline put
// on its end since, which the Flipper's dictionary apps add to a file that
// lacks one (`keys_dict_add_ending_new_line`) - and the copy's source, the
// `.tmp` below, is still beside it: it is removed once the copy reports
// success. Both, and the list on screen is written again - as it is for the
// file as it was read with that copy beside it, a rename that never reached
// the Flipper. Anything else is a change made on the Flipper and is reloaded
// as above, the file as read included once the copy is gone: the rename
// landed and something put it back. A file removed on the Flipper, or its
// last keys deleted there, after that rename went out and before the next
// save looks, with the copy still there, looks the same as one cut short and
// is written over; so does a file put back as it was read beside a copy the
// rename copied and then failed to remove. Nothing else does. That newline
// is never a change of anybody's, on any file.
//
// Two gaps are left, each narrower than a storage message: a card with room
// for the upload and not quite for the copy, whose short write the copy
// reports as success; and an app creating the file in the moment between the
// rename's remove and its copy, which then fails as if the file had been kept
// open - the old keys are only in the `.tmp` by then, and it is deleted.
//
// Two copies of a dictionary can be left beside it:
//
// * `<dictionary>.bak`, which the recovery tools keep while they rewrite a
//   dictionary and leave behind when the rewrite fails. Their next read takes
//   the union of the two (`KeyDictStorage._absorbBackup`); this page does the
//   same - a key in the copy and not in the file is put back at the top and
//   saved - and deletes the copy once a save has landed. Left alone, the copy
//   would bring back at the next recovery run every key deleted here.
// * `<dictionary>.tmp`, which this page writes and renames over the dictionary
//   (`FlipperKeyDictDevice.replace`). A rename cut short leaves it the only
//   whole copy, with the page perhaps long gone, so a whole one - its upload
//   finished, ending in a newline - is taken as the list and saved when the
//   dictionary is cut short of it as above. Without the page there is no
//   telling which save left it, and one that never reached its rename leaves
//   the same: if it only added keys at the bottom, or keys at the end of the
//   dictionary, or the dictionary itself, were deleted on the Flipper since,
//   those keys come back. Losing every key past a cut is the worse mistake.
//   Any other `.tmp` is left alone until the next save's rename consumes it,
//   and a page whose write failed does not call itself saved until one has -
//   except after a write in doubt whose file then changed without being cut
//   short of it: that copy may be the only whole one of the keys past a cut,
//   so it stays, and the page calls itself saved.
import 'dart:async';

import 'package:flipperlib/flipperlib.dart';
import 'package:flutter/foundation.dart';

import '../../../components/path.dart' show basename, dirname;
import '../../../services/guarded.dart';
import '../../../services/key_dicts/built_in_cache.dart';
import '../../../services/key_dicts/key_dict_device.dart';
import '../../../services/key_dicts/key_dict_document.dart';
import '../../../services/logging.dart';
import 'kinds.dart';

/// Whether [file] is what the firmware's rename leaves of a dictionary when
/// its copy of [whole] fails part-way - nothing, or the first bytes of
/// [whole] - allowing for the newline the Flipper's dictionary apps put on the
/// end of a file cut mid-line. Never for an empty [whole], which a copy
/// cannot cut short. See the header.
bool _cutShort(List<int>? file, List<int> whole) {
  if (whole.isEmpty) return false;
  if (file == null) return true;
  if (file.length > whole.length) return false;
  var length = file.length;
  if (length > 0 &&
      file[length - 1] == _newline &&
      whole[length - 1] != _newline) {
    length--;
  }
  if (length >= whole.length) return false;
  for (var i = 0; i < length; i++) {
    if (file[i] != whole[i]) return false;
  }
  return true;
}

const _newline = 0x0A;

enum KeyDictLoad { loading, ready, failed }

/// Why a read or a save did not work, in the words the page needs.
enum KeyDictFailure {
  /// The Flipper did not take the request. The usual reason is an app on it -
  /// an attack - holding the file open: the firmware's open waits for the
  /// file to be closed (`storage_file_open`), so a read, the MD5 check and a
  /// rename all go unanswered until the attack is done, and the whole RPC
  /// session behind them with it. An app that opens the file between the MD5
  /// check and the rename makes the rename wait the same way, and fail
  /// ([FlipperRpcStorageExistException]) if it is still waited on when the
  /// app closes the file. Nothing was damaged either way, and the same
  /// request works once the attack is over.
  busy,

  /// The link to the Flipper was lost.
  disconnected,

  /// Anything else.
  other,
}

/// Where the user's list stands against the file on the Flipper.
enum KeyDictSave {
  /// The Flipper holds what the page shows.
  saved,

  /// An edit is waiting for the burst it belongs to to end.
  pending,

  saving,

  /// The last save did not land. [KeyDictController.saveFailure] says why,
  /// and [KeyDictController.retry] tries again.
  failed,
}

/// A line [KeyDictController.remove] took out, for
/// [KeyDictController.restore] to put back.
///
/// Carries which read of the file it came from, so that an Undo tapped after
/// the file was reloaded under it does nothing: the reload already brought the
/// line back if the delete never reached the Flipper, and putting it back
/// again would write it twice.
typedef RemovedLine = ({KeyLine line, int at, int generation});

/// The entries a clean-up takes out of the user dictionary, by why: their
/// indexes in [KeyDictDocument.entries].
typedef CleanUpPlan = ({Set<int> duplicates, Set<int> inSystem});

class KeyDictController extends ChangeNotifier {
  KeyDictController({
    required this.kind,
    required this._device,
    required this._cache,
    this.saveDelay = const Duration(seconds: 1),
    this.dropGrace = const Duration(seconds: 5),
  }) : _connected = _device.isAlive;

  final KeyDictKind kind;
  final KeyDictDevice _device;
  final BuiltInDictCache _cache;

  /// How long after the last edit a save starts. A seam for tests, which
  /// drive it with fake time.
  final Duration saveDelay;

  /// How long a request error that looks like the link going waits for the
  /// link to be seen going - see [_expectDrop]. A seam for tests.
  final Duration dropGrace;

  KeyDictLoad _load = KeyDictLoad.loading;
  KeyDictFailure? _loadFailure;

  /// What the page shows.
  KeyDictDocument? _doc;

  /// What the Flipper holds, as far as this page knows: the document last read
  /// or written, and its bytes - null for a file that is not there.
  KeyDictDocument? _savedDoc;
  List<int>? _savedBytes;

  /// The MD5s the file can have and still be [_savedBytes]: theirs, and for
  /// bytes that do not end in a newline, theirs with the newline the Flipper's
  /// dictionary apps put on such a file when they open it.
  Set<String?> get _unchanged {
    final saved = _savedBytes;
    // The NFC app's key dictionary screens and dictionary attack, MFKey, and
    // T5577's save and delete open the user file create-if-missing
    // (`KeysDictModeOpenAlways`): an empty one is as missing as none.
    if (saved == null) return {null, md5Of(const [])};
    return {
      md5Of(saved),
      if (saved.isNotEmpty && saved.last != _newline)
        md5Of([...saved, _newline]),
    };
  }

  /// Whether `<dictionary>.tmp` may stand beside the file for the next visit
  /// to take back in: one a read took in, or one a write of this page's left -
  /// a write that failed, other than by an MD5 check's refusal after which
  /// `replace` deleted it. Until a write's rename has consumed it, the page
  /// writes rather than call itself saved, except as the header says for a
  /// write in doubt whose file then changed.
  bool _tmpStanding = false;

  /// A save found the file changed on the Flipper and the read after it
  /// failed: the list the page calls saved is no longer the one there. The
  /// next save reads the file rather than write - an edit back to that list
  /// would otherwise read as saved, with nothing written.
  KeyDictChangedException? _unread;

  /// The last write whose rename went out and did not come back as done - a
  /// failure other than the copy's refusal, which wrote nothing, a dropped
  /// link, a timeout. It may have landed all the same, and when the Flipper
  /// turns out to hold exactly these bytes it did, or never had to: that is
  /// this page's own change, not somebody else's, and no reason to reload.
  /// Bytes that were there already leave its copy in doubt - see [_write].
  /// Their first bytes only, and its rename was cut short - see the header.
  /// A save that failed before its rename went out leaves none: the file was
  /// not touched, and the MD5 check of the next one is all it needs.
  ({KeyDictDocument doc, String md5})? _attempt;

  /// Counts the reads of the user's file; see [RemovedLine].
  int _generation = 0;

  /// Whether the recovery tools' copy of this dictionary was on the card when
  /// it was last read, and has not been deleted since.
  bool _backupStanding = false;

  KeyDictSave _save = KeyDictSave.saved;
  KeyDictFailure? _saveFailure;
  bool _reloadedAfterChange = false;
  bool _reloadUntold = false;

  /// Counts the times the link was seen to go, so that a request error that
  /// looked like it going can be checked against what followed.
  int _drops = 0;
  Timer? _dropCheck;

  /// Whether the failures now reading busy were read so by [_expectDrop]
  /// rather than answered so: a drop seen after all puts them back.
  bool _guessedBusy = false;

  Timer? _timer;
  bool _saveAgain = false;

  /// The write under way; null when there is none.
  Completer<void>? _writing;
  bool get _saving => _writing != null;
  bool _loading = false;
  bool _disposed = false;

  List<String>? _builtIn;
  Set<String> _builtInKeys = const {};
  bool _builtInLoading = false;
  bool _builtInMissing = false;
  KeyDictFailure? _builtInFailure;

  KeyDictLoad get load => _load;
  KeyDictFailure? get loadFailure => _loadFailure;

  /// The user's list, once read.
  KeyDictDocument? get document => _doc;

  KeyDictSave get save => _save;
  KeyDictFailure? get saveFailure => _saveFailure;

  /// Whether anything has been changed on this visit - what makes "saved"
  /// worth saying.
  bool get edited => _edited;
  bool _edited = false;

  /// Whether a save found the file changed on the Flipper and reloaded it in
  /// place of the changes it had. Cleared by the next edit or read.
  bool get reloadedAfterChange => _reloadedAfterChange;

  /// True once for each [reloadedAfterChange]: whether that still has to be
  /// told in a notice. What lasts is the title bar and the overview's row.
  bool takeReloadNotice() {
    final untold = _reloadUntold;
    _reloadUntold = false;
    return untold;
  }

  /// The built-in keys in file order, once read. Empty when this firmware has
  /// no built-in list - see [builtInMissing].
  List<String>? get builtIn => _builtIn;

  /// Whether [key] is in the built-in list. False until that list is read, so
  /// the "also in system dictionary" tag appears when it arrives rather than
  /// holding up the user's list.
  bool isBuiltIn(String key) => _builtInKeys.contains(key);

  /// Whether the Flipper these lists were read from can be reached, as of
  /// construction or the last [linkChanged]. The page offers no edit while it
  /// cannot, and closes what it had open.
  ///
  /// Not a condition of [_editable]: Undo of a delete made just before the
  /// drop still works, and an edit taken is saved once the Flipper is back.
  bool get connected => _connected;
  bool _connected;

  /// Reads the link again after it changed. [rpcReady] says the Flipper now
  /// answers requests, which a link that has just come back does not do at
  /// once.
  ///
  /// Once it does - the same Flipper, see `rebindsTo` - whatever failed for
  /// the link being gone runs again by itself: a save this controller held
  /// on to, otherwise a failed read of the user dictionary, and the system
  /// dictionary's read. A drop is the one failure that ends on its own, and
  /// "Not saved" with a Retry nobody is told to press is an edit that waits
  /// for a Flipper that came back long ago. Only while something calls this:
  /// the overview does, for as long as the tool is open.
  void linkChanged({required bool rpcReady}) {
    if (_disposed) return;
    final now = _device.isAlive;
    if (now != _connected) {
      _connected = now;
      if (!now) {
        _drops++;
        // Later than [dropGrace], but a drop: what it took is retried once
        // the Flipper is back, as the dialog says, not left waiting for Retry.
        if (_guessedBusy) {
          _guessedBusy = false;
          _relabel(KeyDictFailure.busy, KeyDictFailure.disconnected);
        }
      }
      _changed();
    }
    if (!now || !rpcReady) return;
    if (_save == KeyDictSave.failed &&
        _saveFailure == KeyDictFailure.disconnected) {
      unawaited(guarded('[KeyDict] save ${kind.name} once back', retry));
    } else if (_load == KeyDictLoad.failed &&
        _loadFailure == KeyDictFailure.disconnected) {
      unawaited(guarded('[KeyDict] read ${kind.name} once back', reload));
    }
    if (_builtInFailure == KeyDictFailure.disconnected) {
      unawaited(
        guarded('[KeyDict] read built-in ${kind.name} once back', loadBuiltIn),
      );
    }
  }

  bool get builtInLoading => _builtInLoading;

  /// Whether the Flipper has no built-in file for this dictionary.
  bool get builtInMissing => _builtInMissing;
  KeyDictFailure? get builtInFailure => _builtInFailure;

  @override
  void dispose() {
    _disposed = true;
    _dropCheck?.cancel();
    // An edit made just before leaving is still saved: the page going away is
    // not a reason to drop it. The write outlives this notifier, which is why
    // `_changed` checks for it. A write already out picks up the edit when it
    // is done, because the timer is gone - see the end of `_flush`.
    if (_timer != null) {
      _timer!.cancel();
      _timer = null;
      unawaited(guarded('[KeyDict] save on leaving ${kind.name}', _flush));
    }
    super.dispose();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  KeyDictFailure _classify(Object error) {
    // A failure of its own, not one [_expectDrop] guessed at.
    _guessedBusy = false;
    if (!_device.isAlive) return KeyDictFailure.disconnected;
    if (_device.isLinkDrop(error)) {
      _expectDrop();
      return KeyDictFailure.disconnected;
    }
    // What a file held open on the Flipper looks like from here - see busy.
    if (error is TimeoutException || error is FlipperRpcStorageExistException) {
      return KeyDictFailure.busy;
    }
    return KeyDictFailure.other;
  }

  /// A request error that looks like the link going arrives ahead of the
  /// session saying so. One that no drop follows within [dropGrace] - a
  /// request flipperlib timed out before it went out reads the same - is the
  /// Flipper not answering: told as busy, with its Retry, rather than left
  /// waiting for a return that is not coming.
  void _expectDrop() {
    // A save let go with its page can still fail after [dispose].
    if (_disposed) return;
    final drops = _drops;
    _dropCheck?.cancel();
    _dropCheck = Timer(dropGrace, () {
      _dropCheck = null;
      if (_disposed || _drops != drops) return;
      if (_relabel(KeyDictFailure.disconnected, KeyDictFailure.busy)) {
        _guessedBusy = true;
        _changed();
      }
    });
  }

  /// Reads every failure that is [from] as [to]; whether there was one.
  bool _relabel(KeyDictFailure from, KeyDictFailure to) {
    var changed = false;
    if (_save == KeyDictSave.failed && _saveFailure == from) {
      _saveFailure = to;
      changed = true;
    }
    if (_load == KeyDictLoad.failed && _loadFailure == from) {
      _loadFailure = to;
      changed = true;
    }
    if (_builtInFailure == from) {
      _builtInFailure = to;
      changed = true;
    }
    return changed;
  }

  /// Reads the user's list.
  ///
  /// Also what Retry does after a failed read. Refused while an edit is not on
  /// the Flipper - waiting, being written, or refused - because what it read
  /// would replace that edit. [retry] is the way on from a refused one.
  ///
  /// Not the built-in list: the overview reads every user list to count it,
  /// and the stock MIFARE file is 67 KB nobody has asked for yet. The page
  /// asks with [loadBuiltIn].
  ///
  /// [listing] is the dictionary's folder as the caller has just listed it,
  /// so that it is not listed again.
  Future<void> reload({Set<String>? listing}) async {
    if (_loading || _saving || _timer != null) return;
    if (_save == KeyDictSave.failed) return;
    _loading = true;
    _load = KeyDictLoad.loading;
    _loadFailure = null;
    _changed();
    try {
      await _readUser(listing: listing);
      _load = KeyDictLoad.ready;
      _saveFailure = null;
      _reloadedAfterChange = false;
      _reloadUntold = false;
      _afterRead();
    } catch (e) {
      _loadFailure = _classify(e);
      _load = KeyDictLoad.failed;
      LogService.caught('[KeyDict] reading ${kind.paths.user} failed: $e');
    } finally {
      _loading = false;
      _changed();
    }
  }

  /// Reads the file, taken as what the Flipper holds, and the two copies
  /// beside it, which can change what the page shows - see the header.
  ///
  /// The folder is listed first, so that a copy that is not there - the
  /// usual case - costs nothing to look for. Its names are compared without
  /// case: on the card's FAT a name in capitals is the same file.
  ///
  /// Without [takeTemporary] after a save that found the file changed: a
  /// `.tmp` then is this page's own - the refused write's, or the earlier one
  /// in doubt - which it has just decided not to put in place.
  Future<void> _readUser({
    bool takeTemporary = true,
    Set<String>? listing,
  }) async {
    final paths = kind.paths;
    final names = {
      for (final name
          in listing ??
              await _device.files(dirname(paths.user)) ??
              const <String>{})
        name.toLowerCase(),
    };
    Future<List<int>?> readIf(String path) async =>
        names.contains(basename(path).toLowerCase())
        ? _device.read(path)
        : null;

    final bytes = await readIf(paths.user);
    final backup = await readIf(paths.backup);
    final temporary = takeTemporary ? await readIf('${paths.user}.tmp') : null;
    final onCard = _decodeFile(bytes);
    _generation++;
    _setSaved(onCard, bytes);
    _attempt = null;
    _unread = null;
    _backupStanding = backup != null;
    final taken =
        temporary != null &&
            temporary.isNotEmpty &&
            temporary.last == _newline &&
            _cutShort(bytes, temporary)
        ? _decode(temporary)
        : null;
    // Until a rename consumes it, or the next visit takes it again.
    if (taken != null) _tmpStanding = true;
    final shown = taken ?? onCard;
    final doc = backup == null ? shown : shown.absorb(_decode(backup));
    _doc = doc;
    final from = [
      if (taken != null)
        bytes == null
            ? 'the .tmp beside it, the file being missing'
            : 'the .tmp beside it, the file being the start of it',
      if (!identical(doc, shown)) 'the keys of ${paths.backup}',
    ];
    if (from.isNotEmpty) {
      LogService.caught(
        '[KeyDict] ${paths.user}: took in ${from.join(' and ')}; saving it',
      );
    }
  }

  KeyDictDocument _decode(List<int> bytes) =>
      KeyDictDocument.decode(bytes, keyChars: kind.keyChars);

  /// A file's bytes as a document: no file reads as no keys.
  KeyDictDocument _decodeFile(List<int>? bytes) => bytes == null
      ? KeyDictDocument.empty(keyChars: kind.keyChars)
      : _decode(bytes);

  void _setSaved(KeyDictDocument doc, List<int>? bytes) {
    _savedDoc = doc;
    _savedBytes = bytes;
  }

  /// After a read: saved, unless a copy changed what is shown or a `.tmp` may
  /// still stand beside the file; either is saved as an edit would be.
  void _afterRead() {
    if (identical(_doc, _savedDoc) && !_tmpStanding) {
      _save = KeyDictSave.saved;
      return;
    }
    _schedule();
    // Also after a reload inside a save, which [_schedule] leaves as it is.
    _save = KeyDictSave.pending;
  }

  /// Reads the built-in list, from the copy kept under its MD5 when there is
  /// one. Once: a second call after it has been read does nothing, and after
  /// a failure it is the retry.
  Future<void> loadBuiltIn() async {
    if (_builtIn != null || _builtInLoading) return;
    _builtInLoading = true;
    _builtInFailure = null;
    _changed();
    try {
      final path = kind.paths.system;
      final md5 = await _device.md5(path);
      var bytes = md5 == null ? null : await _cache.get(md5);
      if (md5 != null && bytes == null) {
        bytes = await _device.read(path, large: true);
        // Kept under the MD5 of what was read rather than of what was asked
        // about, so a file replaced between the two requests is cached under
        // its own name.
        if (bytes != null) await _cache.put(md5Of(bytes), bytes);
      }
      if (bytes == null) {
        _builtInMissing = true;
        _builtIn = const [];
      } else {
        final doc = _decode(bytes);
        _builtIn = List.unmodifiable([
          for (final entry in doc.entries) ?entry.key,
        ]);
        _builtInKeys = doc.keys;
      }
    } catch (e) {
      _builtInFailure = _classify(e);
      LogService.caught('[KeyDict] reading ${kind.paths.system} failed: $e');
    } finally {
      _builtInLoading = false;
      _changed();
    }
  }

  /// The list, when it may be edited: read, and not being read again.
  KeyDictDocument? get _editable =>
      !_disposed && _load == KeyDictLoad.ready ? _doc : null;

  /// Adds [key] - which must be a key of this dictionary, see
  /// [parseKeyInput] - at the top of the list or the bottom.
  void add(String key, {required bool top}) {
    final doc = _editable;
    if (doc == null) return;
    _edit(doc.insertKey(key, top ? 0 : doc.entries.length));
  }

  /// Removes entry [at], and returns it for [restore].
  RemovedLine? remove(int at) {
    final doc = _editable;
    if (doc == null) return null;
    final line = doc.entries[at];
    _edit(doc.removeAt(at));
    return (line: line, at: at, generation: _generation);
  }

  /// Puts back a line [remove] returned - unless the file has been read again
  /// since, or the line is back already.
  void restore(RemovedLine removed) {
    final doc = _editable;
    if (doc == null || removed.generation != _generation) return;
    if (doc.lines.any((line) => identical(line, removed.line))) return;
    _edit(doc.restore(removed.line, removed.at.clamp(0, doc.entries.length)));
  }

  void move(int from, int to) {
    final doc = _editable;
    if (doc == null || from == to) return;
    _edit(doc.move(from, to));
  }

  void replace(int at, String key) {
    final doc = _editable;
    if (doc == null) return;
    _edit(doc.replaceAt(at, key));
  }

  /// What [cleanUp] would take out now.
  ///
  /// With [duplicates], every copy of a key below its first: the Flipper
  /// tries it again, and for nothing. With [inSystem], every key the system
  /// dictionary has too - found only once that is read, see [isBuiltIn] - and
  /// all its copies, the lower ones counted as duplicates when both are asked
  /// for. A line that is not a key is never taken: its row says what the
  /// Flipper makes of it, and only the user can say what it was meant to be.
  CleanUpPlan planCleanUp({required bool duplicates, required bool inSystem}) {
    final dup = <int>{};
    final sys = <int>{};
    final doc = _doc;
    if (doc != null) {
      final repeats = doc.repeats;
      for (final (i, line) in doc.entries.indexed) {
        final key = line.key;
        if (key == null) continue;
        if (duplicates && repeats[i]) {
          dup.add(i);
        } else if (inSystem && isBuiltIn(key)) {
          sys.add(i);
        }
      }
    }
    return (duplicates: dup, inSystem: sys);
  }

  /// Takes out what [planCleanUp] names, as one edit, and returns it: the
  /// indexes are of the list as it was before. Null while the list may not
  /// be edited - see [_editable].
  CleanUpPlan? cleanUp({required bool duplicates, required bool inSystem}) {
    final doc = _editable;
    if (doc == null) return null;
    final plan = planCleanUp(duplicates: duplicates, inSystem: inSystem);
    final all = {...plan.duplicates, ...plan.inSystem};
    if (all.isNotEmpty) _edit(doc.removeEntries(all));
    return plan;
  }

  void _edit(KeyDictDocument next) {
    _doc = next;
    _edited = true;
    _reloadedAfterChange = false;
    _reloadUntold = false;
    _schedule();
    _changed();
  }

  void _schedule() {
    _timer?.cancel();
    _timer = Timer(saveDelay, () {
      _timer = null;
      unawaited(guarded('[KeyDict] save ${kind.name}', _flush));
    });
    if (_save != KeyDictSave.saving) _save = KeyDictSave.pending;
  }

  /// Saves now, after a save that failed.
  Future<void> retry() => _flushNow();

  Future<void> _flushNow() {
    _timer?.cancel();
    _timer = null;
    return _flush();
  }

  /// Saves whatever is waiting now, and returns once nothing is waiting or
  /// being written: [save] is then [KeyDictSave.saved] or
  /// [KeyDictSave.failed]. What leaving the tool waits on, so that a save
  /// that fails does so where somebody can see it.
  Future<void> settle() async {
    while (true) {
      if (_writing case final writing?) {
        await writing.future;
        continue;
      }
      if (_timer == null && _save != KeyDictSave.pending) return;
      await _flushNow();
      // A flush that left it pending with nothing under way or scheduled
      // would be run again forever, without once giving way to the frame.
      if (_save == KeyDictSave.pending && !_saving && _timer == null) return;
    }
  }

  bool _isSaved(KeyDictDocument doc) {
    final saved = _savedDoc!;
    return identical(doc, saved) || doc.serialize() == saved.serialize();
  }

  Future<void> _flush() async {
    if (_saving) {
      // The edit that scheduled this is not in the write under way; it goes
      // out as soon as that one is over.
      _saveAgain = true;
      return;
    }
    final doc = _doc;
    if (doc == null || _savedDoc == null) return;
    // Not with a write in doubt: the Flipper may hold that one, and a delete
    // undone after it would otherwise read as saved while the key is gone
    // from the card. Nor with a copy left beside the file - see the header -
    // nor after a changed file's read failed - see [_unread].
    if (_attempt == null &&
        _unread == null &&
        !_backupStanding &&
        !_tmpStanding &&
        _isSaved(doc)) {
      // A move and its undo, say: nothing to write.
      _savedDoc = doc;
      _save = KeyDictSave.saved;
      _saveFailure = null;
      _changed();
      return;
    }

    final writing = _writing = Completer<void>();
    _save = KeyDictSave.saving;
    _saveFailure = null;
    _changed();
    try {
      if (_unread case final change?) {
        await _readChanged(change);
      } else {
        await _write(doc);
        _save = identical(_doc, doc) ? KeyDictSave.saved : KeyDictSave.pending;
      }
    } on KeyDictChangedException catch (e) {
      // Changed on the Flipper: whatever became of a write in doubt no longer
      // matters, even if the read below fails.
      _attempt = null;
      _unread = e;
      await _readChanged(e);
    } catch (e) {
      _failed(e);
    } finally {
      _writing = null;
      writing.complete();
      _changed();
    }
    // An edit made while that write was out, whose own timer has already
    // fired - or has not, in which case it will.
    if (_saveAgain && _timer == null) {
      _saveAgain = false;
      await _flush();
    }
  }

  /// Reads the file a save found changed. Every edit not yet on the Flipper
  /// is dropped: each was made on top of a list it no longer holds. A read
  /// that fails leaves [_unread] set.
  Future<void> _readChanged(KeyDictChangedException change) async {
    try {
      await _readUser(takeTemporary: false);
    } catch (e) {
      _failed(e, after: change);
      return;
    }
    _reloadedAfterChange = true;
    _reloadUntold = true;
    _saveAgain = false;
    _afterRead();
    LogService.caught(
      '[KeyDict] $change; reloaded it, and the changes made here since the '
      'last save were not saved',
    );
  }

  /// Puts [doc] on the Flipper, unless the file there changed since it was
  /// read, and then clears the recovery tools' copy.
  Future<void> _write(KeyDictDocument doc) async {
    final path = kind.paths.user;
    final attempt = _attempt;
    if (attempt != null) {
      final current = await _device.md5(path);
      // An empty list the rename removed the file for and did not put back is
      // as good as written: the Flipper reads no file as no keys.
      if (current == attempt.md5 ||
          (current == null && attempt.doc.encode().isEmpty)) {
        // Landed: any copy still beside it is empty or the file itself. Bytes
        // that were there already do not show that the rename went through,
        // though, so then the next write makes sure of the copy.
        if (!_unchanged.contains(attempt.md5)) _tmpStanding = false;
        _setSaved(attempt.doc, current == null ? null : attempt.doc.encode());
      } else {
        // Not what was written: the rename landed and the file changed since,
        // or it never finished. With the copy gone, it landed. With the copy
        // there, the file tells a rename that never reached the Flipper, one
        // cut short, and a change since apart - see the header.
        final copy = await _device.md5('$path.tmp');
        if (copy != attempt.md5) {
          if (copy == null) _tmpStanding = false;
          throw KeyDictChangedException(path);
        }
        if (!_unchanged.contains(current)) {
          final bytes = await _device.read(path);
          if (!_cutShort(bytes, attempt.doc.encode())) {
            // Not written over by the reload: cut short and then changed, the
            // file would leave the copy the only whole one of the keys past
            // the cut. The next save's upload replaces it.
            _tmpStanding = false;
            throw KeyDictChangedException(path, copyLeft: true);
          }
          _setSaved(_decodeFile(bytes), bytes);
          LogService.caught(
            '[KeyDict] $path was cut short by a rename that did not finish; '
            'writing it again',
          );
        }
      }
      _attempt = null;
    }
    if (!_isSaved(doc) || _tmpStanding) {
      final bytes = doc.encode();
      final md5 = md5Of(bytes);
      // Until the rename below has consumed it.
      _tmpStanding = true;
      try {
        await _device.replace(
          path,
          bytes,
          ifMd5: _unchanged,
          onRename: () => _attempt = (doc: doc, md5: md5),
        );
      } on KeyDictChangedException catch (e) {
        // Refused by the MD5 check: `replace` deleted its copy, or says it
        // could not.
        _tmpStanding = e.copyLeft;
        rethrow;
      } on FlipperRpcStorageExistException {
        // The rename's copy found the file there and wrote nothing.
        _attempt = null;
        rethrow;
      }
      _tmpStanding = false;
      _attempt = null;
      _setSaved(doc, bytes);
    }
    if (_backupStanding) {
      try {
        await _device.delete(kind.paths.backup);
        _backupStanding = false;
      } catch (e) {
        // The save itself landed. The copy is tried again with the next one;
        // until then a recovery run would put back keys deleted here.
        LogService.caught('[KeyDict] deleting ${kind.paths.backup} failed: $e');
      }
    }
  }

  /// A save that failed - or, [after] a save found the file changed, the
  /// read that was to show the change.
  void _failed(Object error, {KeyDictChangedException? after}) {
    _saveFailure = _classify(error);
    _save = KeyDictSave.failed;
    final path = kind.paths.user;
    LogService.caught(
      after == null
          ? '[KeyDict] saving $path failed: $error'
          : '[KeyDict] reading $path again failed: $error, after $after',
    );
  }
}
