// The three things the key dictionary page asks of a Flipper: read a file,
// say whether it is still what was read, and replace it.
//
// An interface over the client rather than the client itself, because what
// the page does with these - coalescing saves, telling a changed file from an
// unchanged one, putting a failed save on screen - is what its tests are
// about, and none of that needs a protobuf frame to be checked.
import 'package:crypto/crypto.dart';
import 'package:flipperlib/flipperlib.dart';

abstract interface class KeyDictDevice {
  /// [path]'s bytes, or null when there is no such file - which for a user
  /// dictionary is the normal state of a Flipper nobody has added a key on.
  Future<List<int>?> read(String path, {bool large = false});

  /// [path]'s MD5 as lower-case hex, or null when there is no such file.
  Future<String?> md5(String path);

  /// The names of the files in [directory], or null when there is no such
  /// directory.
  Future<Set<String>?> files(String directory);

  /// Replaces [path] with [bytes], so that a failure part-way leaves either
  /// the old file or the new one whole on the card.
  Future<void> replace(String path, List<int> bytes);

  /// Whether the Flipper the page was opened on is still the one connected.
  bool get isAlive;
}

/// MD5 of [bytes] in the spelling [KeyDictDevice.md5] uses.
String md5Of(List<int> bytes) => md5.convert(bytes).toString();

/// [KeyDictDevice] over a [FlipperClient].
///
/// Every request runs under the session that was current when this was built,
/// so a save that outlives a switch to another Flipper fails rather than
/// writing this dictionary onto that one. flipperlib promises a request under
/// a dead binding fails instead of retargeting - the same guarantee the
/// Ultralight-C page relies on for its writes.
final class FlipperKeyDictDevice implements KeyDictDevice {
  FlipperKeyDictDevice(this._client) : _binding = _client.bindCurrentSession();

  final FlipperClient _client;
  final FlipperSessionBinding _binding;

  @override
  bool get isAlive => _binding.isAlive;

  @override
  Future<List<int>?> read(String path, {bool large = false}) =>
      _binding.run(() async {
        try {
          return await _client.storageReadChunked(
            path,
            // A user dictionary is what the person is waiting on. The stock
            // MIFARE one is 67 KB the page can show without, so it queues
            // behind anything they asked for.
            priority: large
                ? FlipperRequestPriority.background
                : FlipperRequestPriority.foreground,
          );
        } on FlipperRpcStorageNotExistException {
          return null;
        }
      });

  @override
  Future<String?> md5(String path) => _binding.run(() async {
    try {
      final batch = await _client.storageMd5sum(
        Md5sumRequest(path: path),
        priority: FlipperRequestPriority.foreground,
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
  Future<Set<String>?> files(String directory) => _binding.run(() async {
    try {
      final batch = await _client.storageList(
        ListRequest(path: directory),
        priority: FlipperRequestPriority.foreground,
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

  /// Written beside the dictionary, then renamed over it.
  ///
  /// The firmware's storage write opens its target with CREATE_ALWAYS, so a
  /// write straight to the dictionary truncates it on the first frame, and one
  /// that then fails leaves neither the old keys nor the new. Its rename is
  /// remove-then-copy-then-remove (`storage_common_rename`), so at every point
  /// one complete copy is on the card: the dictionary until the copy starts,
  /// the temporary file until the copy has finished.
  ///
  /// A dictionary the Flipper has open - an attack running - fails the rename
  /// with [FlipperRpcStorageAlreadyOpenException] and is left untouched: the
  /// remove's refusal is ignored there and the copy's open refuses again.
  ///
  /// Foreground, unlike the storage calls' own defaults: the page says
  /// "Saving…" until this is done, so it is something the person is waiting
  /// on, and a dictionary is a few kilobytes.
  @override
  Future<void> replace(String path, List<int> bytes) => _binding.run(() async {
    const priority = FlipperRequestPriority.foreground;
    final temporary = '$path.tmp';
    final rename = RenameRequest(oldPath: temporary, newPath: path);
    await _client.storageWriteChunked(temporary, bytes, priority: priority);
    try {
      await _client.storageRename(rename, priority: priority);
    } on FlipperRpcStorageExistException {
      // Unleashed renames over an existing file. A firmware that refuses to
      // gets the old file removed first: the temporary copy is whole by now,
      // so there is still one complete copy on the card throughout.
      await _client.storageDelete(
        DeleteRequest(path: path),
        priority: priority,
      );
      await _client.storageRename(rename, priority: priority);
    }
  });
}
