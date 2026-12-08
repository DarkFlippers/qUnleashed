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
// The one exception is a save whose outcome is unknown - its answer lost - after
// which the file is neither what was read nor what was written. That is either
// a change made on the Flipper or this page's own rename broken part-way, which
// leaves the file cut short; the two cannot be told apart, and reloading would
// lose every key past the cut in the second. So the page keeps every key of
// both, its list and the file, and saves that.
//
// Two copies of a dictionary can be left beside it, and each is read back in -
// a key in the copy and not in the file is put back at the top and saved:
//
// * `<dictionary>.bak`, which the recovery tools keep while they rewrite a
//   dictionary and leave behind when the rewrite fails. Their next read takes
//   the union of the two (`KeyDictStorage._absorbBackup`); this page does the
//   same, and deletes the copy once a save has landed. Left alone, the copy
//   would bring back at the next recovery run every key deleted here.
// * `<dictionary>.tmp`, which this page writes and renames over the dictionary
//   (`FlipperKeyDictDevice.replace`). A rename whose copy fails part-way
//   leaves it the only whole copy, with the page perhaps long gone. Keys only:
//   an upload cut short ends in half a line. The next save's rename consumes
//   it.
import 'dart:async';

import 'package:flipperlib/flipperlib.dart';
import 'package:flutter/foundation.dart';

import '../../../services/guarded.dart';
import '../../../services/key_dicts/built_in_cache.dart';
import '../../../services/key_dicts/key_dict_device.dart';
import '../../../services/key_dicts/key_dict_document.dart';
import '../../../services/logging.dart';
import 'kinds.dart';

String _folderOf(String path) => path.substring(0, path.lastIndexOf('/'));

String _nameOf(String path) => path.substring(path.lastIndexOf('/') + 1);

enum KeyDictLoad { loading, ready, failed }

/// Why a read or a save did not work, in the words the page needs.
enum KeyDictFailure {
  /// The Flipper did not answer in time. The usual reason is an app on it -
  /// an attack - holding the file open: the firmware's open waits for the
  /// file to be closed (`storage_file_open`), so a read, the MD5 check and a
  /// rename all go unanswered until the attack is done, and the whole RPC
  /// session behind them with it. Nothing was damaged, and the same request
  /// works once the attack is over.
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

class KeyDictController extends ChangeNotifier {
  KeyDictController({
    required this.kind,
    required this._device,
    required this._cache,
    this.saveDelay = const Duration(seconds: 1),
  });

  final KeyDictKind kind;
  final KeyDictDevice _device;
  final BuiltInDictCache _cache;

  /// How long after the last edit a save starts. A seam for tests, which
  /// drive it with fake time.
  final Duration saveDelay;

  KeyDictLoad _load = KeyDictLoad.loading;
  KeyDictFailure? _loadFailure;

  /// What the page shows.
  KeyDictDocument? _doc;

  /// What the Flipper holds, as far as this page knows: the document last read
  /// or written, and the MD5 of its bytes - null for a file that is not there.
  KeyDictDocument? _savedDoc;
  String? _savedMd5;

  /// The last write whose answer did not come back - a dropped link, a
  /// timeout. It may have landed all the same, and when the Flipper turns out
  /// to hold exactly these bytes it did: that is this page's own change, not
  /// somebody else's, and no reason to reload.
  ({KeyDictDocument doc, String md5})? _attempt;

  /// Counts the reads of the user's file; see [RemovedLine].
  int _generation = 0;

  /// Whether the recovery tools' copy of this dictionary was on the card when
  /// it was last read, and has not been deleted since.
  bool _backupStanding = false;

  KeyDictSave _save = KeyDictSave.saved;
  KeyDictFailure? _saveFailure;
  bool _reloadedAfterChange = false;

  Timer? _timer;
  bool _saving = false;
  bool _saveAgain = false;
  Completer<void>? _writing;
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

  /// The built-in keys in file order, once read. Empty when this firmware has
  /// no built-in list - see [builtInMissing].
  List<String>? get builtIn => _builtIn;

  /// Whether [key] is in the built-in list. False until that list is read, so
  /// the "also built-in" badge appears when it arrives rather than holding up
  /// the user's list.
  bool isBuiltIn(String key) => _builtInKeys.contains(key);

  bool get builtInLoading => _builtInLoading;

  /// Whether the Flipper has no built-in file for this dictionary.
  bool get builtInMissing => _builtInMissing;
  KeyDictFailure? get builtInFailure => _builtInFailure;

  @override
  void dispose() {
    _disposed = true;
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
    if (!_device.isAlive) return KeyDictFailure.disconnected;
    // A timeout is what a file held open on the Flipper looks like from here;
    // the other two are its rare direct answers - the delete of the recovery
    // tools' copy, and a rename that found the dictionary still there.
    if (error is TimeoutException ||
        error is FlipperRpcStorageAlreadyOpenException ||
        error is FlipperRpcStorageExistException) {
      return KeyDictFailure.busy;
    }
    return KeyDictFailure.other;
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
  Future<void> reload() async {
    if (_loading || _saving || _timer != null) return;
    if (_save == KeyDictSave.failed) return;
    _loading = true;
    _load = KeyDictLoad.loading;
    _loadFailure = null;
    _changed();
    try {
      await _readUser();
      _load = KeyDictLoad.ready;
      _saveFailure = null;
      _reloadedAfterChange = false;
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

  /// Reads the file and the recovery tools' copy, and takes them as what the
  /// Flipper holds and what the page shows.
  ///
  /// The folder is listed first, so that a copy that is not there - the
  /// usual case - costs nothing to look for.
  Future<void> _readUser() async {
    final paths = kind.paths;
    final names = await _device.files(_folderOf(paths.user)) ?? const {};
    Future<KeyDictDocument?> readIf(String path) async {
      if (!names.contains(_nameOf(path))) return null;
      final bytes = await _device.read(path);
      return bytes == null ? null : _decode(bytes);
    }

    final bytes = names.contains(_nameOf(paths.user))
        ? await _device.read(paths.user)
        : null;
    final backup = await readIf(paths.backup);
    final temporary = await readIf('${paths.user}.tmp');
    final onCard = bytes == null
        ? KeyDictDocument.empty(keyChars: kind.keyChars)
        : _decode(bytes);
    _generation++;
    _savedDoc = onCard;
    _savedMd5 = bytes == null ? null : md5Of(bytes);
    _attempt = null;
    _backupStanding = backup != null;
    var doc = onCard;
    if (backup != null) doc = doc.absorb(backup);
    if (temporary != null) doc = doc.absorb(temporary, keysOnly: true);
    _doc = doc;
  }

  KeyDictDocument _decode(List<int> bytes) =>
      KeyDictDocument.decode(bytes, keyChars: kind.keyChars);

  /// After a read: saved, unless a copy put lines back, which are saved as
  /// an edit would be.
  void _afterRead() {
    final doc = _doc!;
    if (identical(doc, _savedDoc)) {
      _save = KeyDictSave.saved;
      return;
    }
    LogService.warn(
      '[KeyDict] ${kind.paths.user}: put back '
      '${doc.entries.length - _savedDoc!.entries.length} line(s) from '
      '${kind.paths.backup} or the .tmp beside it, left behind by a write '
      'that did not finish',
    );
    _schedule();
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
        final doc = KeyDictDocument.decode(bytes, keyChars: kind.keyChars);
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

  void _edit(KeyDictDocument next) {
    _doc = next;
    _edited = true;
    _reloadedAfterChange = false;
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
  Future<void> retry() async {
    _timer?.cancel();
    _timer = null;
    await _flush();
  }

  /// Saves whatever is waiting now, and returns once nothing is waiting or
  /// being written: [save] is then [KeyDictSave.saved] or
  /// [KeyDictSave.failed]. What leaving the tool waits on, so that a save
  /// that fails does so where somebody can see it.
  Future<void> settle() async {
    while (true) {
      if (_writing case final writing? when _saving) {
        await writing.future;
        continue;
      }
      if (_timer == null && _save != KeyDictSave.pending) return;
      _timer?.cancel();
      _timer = null;
      await _flush();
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
    // Not with a write whose answer was lost: the Flipper may hold that one,
    // and a delete undone after it would otherwise read as saved while the
    // key is gone from the card.
    if (_attempt == null && !_backupStanding && _isSaved(doc)) {
      // A move and its undo, say: nothing to write.
      _savedDoc = doc;
      _save = KeyDictSave.saved;
      _saveFailure = null;
      _changed();
      return;
    }

    _saving = true;
    final writing = _writing = Completer<void>();
    _save = KeyDictSave.saving;
    _saveFailure = null;
    _changed();
    try {
      final written = await _write(doc);
      _save = identical(_doc, written)
          ? KeyDictSave.saved
          : KeyDictSave.pending;
    } on KeyDictChangedException catch (e) {
      // Refused before the rename, so it certainly did not land - not a write
      // of unknown outcome, even if the read below fails.
      _attempt = null;
      // Edits made while this was out are dropped with the rest: they were
      // made on top of a list the Flipper no longer holds.
      try {
        await _readUser();
        _reloadedAfterChange = true;
        _saveAgain = false;
        _afterRead();
        LogService.caught(
          '[KeyDict] $e; reloaded it, and the changes made here since the '
          'last save were not saved',
        );
      } catch (e) {
        _failed(e);
      }
    } catch (e) {
      _failed(e);
    } finally {
      _saving = false;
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

  /// Puts [doc] on the Flipper, unless the file there changed since it was
  /// read, and then clears the recovery tools' copy. Returns what it put
  /// there: [doc], or after a write of unknown outcome possibly more - see
  /// [_keepBoth].
  Future<KeyDictDocument> _write(KeyDictDocument doc) async {
    final path = kind.paths.user;
    final attempt = _attempt;
    if (attempt != null) {
      final current = await _device.md5(path);
      if (current == attempt.md5) {
        _savedDoc = attempt.doc;
        _savedMd5 = current;
      } else if (current != _savedMd5) {
        doc = await _keepBoth();
      }
      _attempt = null;
    }
    if (!_isSaved(doc)) {
      final bytes = doc.encode();
      final md5 = md5Of(bytes);
      _attempt = (doc: doc, md5: md5);
      await _device.replace(path, bytes, ifMd5: _savedMd5);
      _attempt = null;
      _savedDoc = doc;
      _savedMd5 = md5;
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
    return doc;
  }

  /// After a write whose answer was lost, the file is neither what was read
  /// nor what was written: changed on the Flipper, or cut short by this
  /// page's own rename failing part-way. Takes it as what the Flipper holds,
  /// and returns the list on screen with every key of the file it lacks put
  /// on top - the keys of both, so that neither case loses one. Keys only: a
  /// file cut short ends in half a line.
  Future<KeyDictDocument> _keepBoth() async {
    final path = kind.paths.user;
    final bytes = await _device.read(path);
    final onCard = bytes == null
        ? KeyDictDocument.empty(keyChars: kind.keyChars)
        : _decode(bytes);
    _savedDoc = onCard;
    _savedMd5 = bytes == null ? null : md5Of(bytes);
    final kept = _doc!.absorb(onCard, keysOnly: true);
    if (!identical(kept, _doc)) {
      // An Undo from before this would put back a key the file may have
      // brought back already.
      _generation++;
      _doc = kept;
    }
    LogService.warn(
      '[KeyDict] $path is neither what was read nor what was last written; '
      'kept the keys of both',
    );
    return kept;
  }

  void _failed(Object error) {
    _saveFailure = _classify(error);
    _save = KeyDictSave.failed;
    LogService.caught('[KeyDict] saving ${kind.paths.user} failed: $error');
  }
}
