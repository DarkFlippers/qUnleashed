// Copies of the Flipper's built-in key dictionaries, kept by MD5.
//
// The stock MIFARE Classic dictionary is 67 KB, and reading it over Bluetooth
// takes the better part of half a minute - for a list that changes only with a
// firmware update. Asking the Flipper for the file's MD5 is one round trip, so
// a copy kept under that MD5 is valid exactly as long as the file on the card
// is the same file, whichever Flipper it came from.
import 'dart:io' as io;

import 'package:path_provider/path_provider.dart';

import '../../components/path.dart';
import '../logging.dart';
import 'key_dict_device.dart';

abstract interface class BuiltInDictCache {
  /// The bytes kept under [md5], or null when there are none.
  Future<List<int>?> get(String md5);

  /// Keeps [bytes] under [md5]. Best-effort: a cache that cannot be written is
  /// a slower next visit, not a failure.
  Future<void> put(String md5, List<int> bytes);
}

/// [BuiltInDictCache] in the app's support folder, which the Windows
/// uninstaller's "delete data" removes along with the rest of it.
final class FileBuiltInDictCache implements BuiltInDictCache {
  /// [root] is where the copies go, under `key_dict_cache`; a test points it
  /// at a temporary folder.
  const FileBuiltInDictCache({this._root = getApplicationSupportDirectory});

  final Future<io.Directory> Function() _root;

  static final _md5 = RegExp(r'^[0-9a-f]{32}$');

  Future<io.File?> _file(String md5) async {
    // The name is a path segment, and it came off a device.
    if (!_md5.hasMatch(md5)) return null;
    final root = await _root();
    return io.File(pathJoin([root.path, 'key_dict_cache', md5]));
  }

  /// The copy, only if its bytes still have the MD5 it is named by.
  ///
  /// Checked rather than trusted: a copy cut short - the disk filled, or the
  /// app was stopped part-way through [put] on a platform where the rename is
  /// not atomic - would otherwise be served as the built-in list until the
  /// firmware changes, short of keys and of the "also built-in" tags they
  /// carry.
  @override
  Future<List<int>?> get(String md5) async {
    try {
      final file = await _file(md5);
      if (file == null || !await file.exists()) return null;
      final bytes = await file.readAsBytes();
      if (md5Of(bytes) == md5) return bytes;
      await file.delete();
      throw StateError('the copy no longer matches its MD5; deleted it');
    } catch (e) {
      LogService.caught('[KeyDict] reading the cached copy $md5 failed: $e');
      return null;
    }
  }

  /// Written beside its name and renamed onto it, so the name only ever holds
  /// a whole copy.
  @override
  Future<void> put(String md5, List<int> bytes) async {
    try {
      final file = await _file(md5);
      if (file == null) return;
      await file.parent.create(recursive: true);
      final part = io.File('${file.path}.part');
      await part.writeAsBytes(bytes, flush: true);
      await part.rename(file.path);
    } catch (e) {
      LogService.caught('[KeyDict] keeping a copy under $md5 failed: $e');
    }
  }
}
