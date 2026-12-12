// What the key dictionary page asks of a Flipper: read a file, list a folder,
// say whether a file is still what was read, replace one, delete one.
//
// An interface over the client rather than the client itself, because what
// the page does with these - coalescing saves, telling a changed file from an
// unchanged one, putting a failed save on screen - is what its tests are
// about, and none of that needs a protobuf frame to be checked.

// Its tests know these as this file's; they moved to be shared.
export '../same_flipper.dart' show rebindsTo, unitId;

import 'package:crypto/crypto.dart';
import 'package:flipperlib/flipperlib.dart';

import '../same_flipper.dart';

abstract interface class KeyDictDevice {
  /// [path]'s bytes, or null when there is no such file - which for a user
  /// dictionary is the normal state of a Flipper nobody has added a key on.
  Future<List<int>?> read(String path, {bool large = false});

  /// [path]'s MD5 as lower-case hex, or null when there is no such file.
  Future<String?> md5(String path);

  /// The names of the files in [directory], or null when there is no such
  /// directory.
  Future<Set<String>?> files(String directory);

  /// Replaces [path] with [bytes], provided its MD5 is still one of [ifMd5] -
  /// null for a file that is not there - when the new bytes are ready to take its
  /// place. Throws [KeyDictChangedException] otherwise, leaving [path] as it
  /// is.
  ///
  /// A failure part-way leaves [path] whole, old or new - except a rename
  /// whose copy fails part-way, which leaves [path] missing or cut short to
  /// the first bytes of [bytes], and `<path>.tmp` the only whole copy.
  /// [onRename] is called as the rename goes out: a failure before it left
  /// [path] untouched, and only one after it can have done that.
  Future<void> replace(
    String path,
    List<int> bytes, {
    required Set<String?> ifMd5,
    void Function()? onRename,
  });

  /// Deletes [path]. One that is not there is not an error.
  Future<void> delete(String path);

  /// Whether the Flipper the page was opened on is connected.
  bool get isAlive;

  /// Whether [error] is the link to the Flipper going. A request out when it
  /// goes fails at once, before the session is torn down and [isAlive] says
  /// so - and the drop always follows. A Flipper that stopped answering is not
  /// one: its request fails with a timeout (#593).
  bool isLinkDrop(Object error);
}

/// A save refused because the file changed on the Flipper since it was read.
class KeyDictChangedException implements Exception {
  const KeyDictChangedException(this.path, {this.copyLeft = false});

  final String path;

  /// Whether a copy written beside the file is still there: one
  /// [KeyDictDevice.replace] could not delete, or one `KeyDictController`
  /// leaves as the only whole copy of a list a rename cut short.
  final bool copyLeft;

  @override
  String toString() =>
      'KeyDictChangedException: $path changed on the Flipper'
      '${copyLeft ? ', and the copy written beside it is still there' : ''}';
}

/// MD5 of [bytes] in the spelling [KeyDictDevice.md5] uses.
String md5Of(List<int> bytes) => md5.convert(bytes).toString();

/// [KeyDictDevice] over a [FlipperClient].
///
/// Every request runs under the session that was current when this was built
/// - or a later session to the same Flipper, see [rebindsTo] - so a save that
/// outlives a switch to another Flipper fails rather than writing this
/// dictionary onto that one.
///
/// None of them is [FlipperRequestPriority.foreground]. flipperlib sends a
/// foreground request to the Flipper on screen whatever task it runs in
/// (`FlipperClient._sessionFor`), so the binding would not hold for it: a save
/// let go as the user switched Flipper would land on the other one. The user
/// list is [FlipperRequestPriority.unattended], the ordinary business of a
/// task, and still ahead of the built-in list's bulk read.
final class FlipperKeyDictDevice implements KeyDictDevice {
  FlipperKeyDictDevice(this._client) : _flipper = SameFlipper(_client);

  final FlipperClient _client;
  final SameFlipper _flipper;

  static const _priority = FlipperRequestPriority.unattended;

  FlipperSessionBinding get _session => _flipper.binding;

  @override
  bool get isAlive => _session.isAlive;

  @override
  bool isLinkDrop(Object error) => _client.isLinkDropError(error);

  @override
  Future<List<int>?> read(String path, {bool large = false}) =>
      _session.run(() async {
        try {
          return await _client.storageReadChunked(
            path,
            // The stock MIFARE list is 67 KB the page can show without, so it
            // queues behind anything else this task asks for.
            priority: large ? FlipperRequestPriority.background : _priority,
          );
        } on FlipperRpcStorageNotExistException {
          return null;
        }
      });

  @override
  Future<String?> md5(String path) => _session.run(() async {
    try {
      final batch = await _client.storageMd5sum(
        Md5sumRequest(path: path),
        priority: _priority,
      );
      if (batch.items.isEmpty) {
        throw StateError('No MD5 in the answer for $path');
      }
      return batch.items.first.md5sum.toLowerCase();
    } on FlipperRpcStorageNotExistException {
      return null;
    }
  });

  @override
  Future<Set<String>?> files(String directory) => _session.run(() async {
    try {
      final batch = await _client.storageList(
        ListRequest(path: directory),
        priority: _priority,
      );
      return {
        for (final response in batch.items)
          for (final file in response.file)
            if (file.type == File_FileType.FILE) file.name,
      };
    } on FlipperRpcStorageNotExistException {
      return null;
    }
  });

  @override
  Future<void> delete(String path) => _session.run(() async {
    try {
      await _client.storageDelete(
        DeleteRequest(path: path),
        priority: _priority,
      );
    } on FlipperRpcStorageNotExistException {
      return;
    }
  });

  /// Written beside the dictionary, checked, then renamed over it.
  ///
  /// The RPC storage write opens its target with CREATE_ALWAYS, so a write
  /// straight to the dictionary truncates it on the first frame, and one that
  /// then fails leaves neither the old keys nor the new. The firmware's rename
  /// (`storage_common_rename`) removes the target and copies the source onto
  /// it, so the dictionary is whole until the rename and new after it.
  ///
  /// The MD5 is checked after the upload, not before it: the upload restarts
  /// by itself after a dropped link, which can take up to the reconnect's
  /// deadline - about a minute and a half - and a key the Flipper added in
  /// that time would otherwise be written over.
  ///
  /// A dictionary an app on the Flipper has open - an attack working through
  /// it - is not refused: the firmware's open waits for it to close
  /// (`storage_file_open`), so the MD5 check, like a read, has no answer until
  /// the attack ends, and the request times out first. An app that opens it
  /// between the check and the rename makes the rename's remove fail; its copy
  /// then waits for the file as the check would have, and fails with
  /// [FlipperRpcStorageExistException] without writing to it.
  ///
  /// The temporary file is deleted when the Flipper said the dictionary was
  /// not touched: it changed, or the rename's copy found it there. After any
  /// other failure it stays, because a rename whose copy failed part-way
  /// leaves it the only whole copy on the card - and after a timeout the
  /// session is still waiting, so a delete would only wait behind it.
  @override
  Future<void> replace(
    String path,
    List<int> bytes, {
    required Set<String?> ifMd5,
    void Function()? onRename,
  }) => _session.run(() async {
    final temporary = '$path.tmp';
    await _client.storageWriteChunked(temporary, bytes, priority: _priority);
    if (!ifMd5.contains(await md5(path))) {
      throw KeyDictChangedException(path, copyLeft: !await _discard(temporary));
    }
    onRename?.call();
    try {
      await _client.storageRename(
        RenameRequest(oldPath: temporary, newPath: path),
        priority: _priority,
      );
    } on FlipperRpcStorageExistException {
      await _discard(temporary);
      rethrow;
    }
  });

  /// Deletes a temporary file nobody needs, and says whether it is gone. The
  /// refusal being reported is the failure that matters; one left behind is
  /// taken as the list only if it ends in a newline and the dictionary is
  /// missing or cut short of it - see `KeyDictController` - and the page
  /// writes until a rename has consumed it.
  Future<bool> _discard(String temporary) async {
    try {
      await delete(temporary);
      return true;
    } catch (_) {
      return false;
    }
  }
}
