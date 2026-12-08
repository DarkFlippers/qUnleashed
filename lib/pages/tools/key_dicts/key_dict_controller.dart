// One key dictionary on the page: the user's list, which this edits, and the
// built-in list beside it, which it only reads.
//
// Every edit is saved, about a second after the last one, as one write of the
// whole file - the Flipper's storage has no append or insert, so a delete or a
// move is a rewrite whatever happens. Measured on real uploads (Android, BLE)
// that is about half a second for a list of fifty MIFARE keys and climbs at
// roughly a second per 3 KB, so a burst of drags or deletes is collected into
// one write rather than paying that once per edit.
//
// Two things can change the file besides this page: the Flipper itself (its
// NFC app's Add and "Save keys", MFKey, the T5577 app's sniffer) and the
// recovery tools on this app. So before every write the file's MD5 is checked
// against the one this page last read or wrote. A different one means a key
// was added that this page has never seen, and writing would delete it - a
// password recovered off the air may not be capturable twice. The page reloads
// instead and says the change it had was not saved. Merging the two was
// weighed and not done: a merge that guesses wrong loses a key just as surely,
// and the window is one burst of edits.
import 'dart:async';

import 'package:flipperlib/flipperlib.dart';
import 'package:flutter/foundation.dart';

import '../../../services/guarded.dart';
import '../../../services/key_dicts/built_in_cache.dart';
import '../../../services/key_dicts/key_dict_device.dart';
import '../../../services/key_dicts/key_dict_document.dart';
import '../../../services/logging.dart';
import 'kinds.dart';

/// Where the user's list is.
enum KeyDictLoad { loading, ready, failed }

/// Why a read or a save did not work, in the words the page needs.
enum KeyDictFailure {
  /// The Flipper has the file open: an attack running, or its own dictionary
  /// screen. It refuses rather than letting two writers at it, so nothing was
  /// damaged and the same request works once it is done.
  inUse,

  /// The Flipper the page was opened on is no longer connected.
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

  KeyDictSave _save = KeyDictSave.saved;
  KeyDictFailure? _saveFailure;
  bool _reloadedAfterChange = false;

  Timer? _timer;
  bool _saving = false;
  bool _saveAgain = false;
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

  /// Whether the last save found the file changed on the Flipper and
  /// reloaded it in place of the edits it had. Cleared by the next edit.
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
    // `_changed` checks for it.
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
    if (error is FlipperRpcStorageAlreadyOpenException) {
      return KeyDictFailure.inUse;
    }
    if (!_device.isAlive) return KeyDictFailure.disconnected;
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
      final bytes = await _device.read(kind.paths.user);
      _adopt(bytes);
      _load = KeyDictLoad.ready;
      _save = KeyDictSave.saved;
      _saveFailure = null;
      _reloadedAfterChange = false;
    } catch (e) {
      _loadFailure = _classify(e);
      _load = KeyDictLoad.failed;
      LogService.caught('[KeyDict] reading ${kind.paths.user} failed: $e');
    } finally {
      _loading = false;
      _changed();
    }
  }

  /// Takes [bytes] as what the Flipper holds and what the page shows.
  void _adopt(List<int>? bytes) {
    final doc = bytes == null
        ? KeyDictDocument.empty(keyChars: kind.keyChars)
        : KeyDictDocument.decode(bytes, keyChars: kind.keyChars);
    _doc = doc;
    _savedDoc = doc;
    _savedMd5 = bytes == null ? null : md5Of(bytes);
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

  /// Adds [key] - which must be a key of this dictionary, see
  /// [parseKeyInput] - at the top of the list or the bottom.
  void add(String key, {required bool top}) {
    final doc = _doc;
    if (doc == null) return;
    _edit(doc.insertKey(key, top ? 0 : doc.entries.length));
  }

  /// Removes entry [at] and returns it, for [restore].
  KeyLine? remove(int at) {
    final doc = _doc;
    if (doc == null) return null;
    final line = doc.entries[at];
    _edit(doc.removeAt(at));
    return line;
  }

  /// Puts back a line [remove] returned.
  void restore(KeyLine line, int at) {
    final doc = _doc;
    if (doc == null) return;
    _edit(doc.restore(line, at.clamp(0, doc.entries.length)));
  }

  void move(int from, int to) {
    final doc = _doc;
    if (doc == null || from == to) return;
    _edit(doc.move(from, to));
  }

  void replace(int at, String key) {
    final doc = _doc;
    if (doc == null) return;
    _edit(doc.replaceAt(at, key));
  }

  void _edit(KeyDictDocument next) {
    if (_load != KeyDictLoad.ready) return;
    _doc = next;
    _edited = true;
    _reloadedAfterChange = false;
    _timer?.cancel();
    _timer = Timer(saveDelay, () {
      _timer = null;
      unawaited(guarded('[KeyDict] save ${kind.name}', _flush));
    });
    if (_save != KeyDictSave.saving) _save = KeyDictSave.pending;
    _changed();
  }

  /// Saves now, after a save that failed.
  Future<void> retry() async {
    _timer?.cancel();
    _timer = null;
    await _flush();
  }

  Future<void> _flush() async {
    if (_saving) {
      // The edit that scheduled this is not in the write under way; it goes
      // out as soon as that one is over.
      _saveAgain = true;
      return;
    }
    final doc = _doc;
    final saved = _savedDoc;
    if (doc == null || saved == null) return;
    if (identical(doc, saved) || doc.serialize() == saved.serialize()) {
      // A move and its undo: nothing to write.
      _savedDoc = doc;
      _save = KeyDictSave.saved;
      _saveFailure = null;
      _changed();
      return;
    }

    _saving = true;
    _save = KeyDictSave.saving;
    _saveFailure = null;
    _changed();
    try {
      final path = kind.paths.user;
      if (await _device.md5(path) != _savedMd5) {
        // Edits made while this was out are dropped with the rest: they were
        // made on top of a list the Flipper no longer holds.
        _adopt(await _device.read(path));
        _reloadedAfterChange = true;
        _saveAgain = false;
        _save = KeyDictSave.saved;
        LogService.caught(
          '[KeyDict] $path changed on the Flipper since it was read; '
          'reloaded it, and the edit made here was not saved',
        );
      } else {
        final bytes = doc.encode();
        await _device.replace(path, bytes);
        _savedDoc = doc;
        _savedMd5 = md5Of(bytes);
        _save = identical(_doc, doc) ? KeyDictSave.saved : KeyDictSave.pending;
      }
    } catch (e) {
      _saveFailure = _classify(e);
      _save = KeyDictSave.failed;
      LogService.caught('[KeyDict] saving ${kind.paths.user} failed: $e');
    } finally {
      _saving = false;
      _changed();
    }
    // An edit made while that write was out, whose own timer has already
    // fired - or has not, in which case it will.
    if (_saveAgain && _timer == null) {
      _saveAgain = false;
      await _flush();
    }
  }
}
