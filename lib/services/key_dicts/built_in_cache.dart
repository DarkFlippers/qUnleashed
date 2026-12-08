// Copies of the Flipper's built-in key dictionaries, kept by MD5.
//
// The stock MIFARE Classic dictionary is 67 KB, and reading it over Bluetooth
// takes the better part of half a minute - for a list that changes only with a
// firmware update. Asking the Flipper for the file's MD5 is one round trip, so
// a copy kept under that MD5 is valid exactly as long as the file on the card
// is the same file, whichever Flipper it came from.
import 'dart:io' as io;

import 'package:path_provider/path_provider.dart';

import '../logging.dart';
import '../../components/path.dart';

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
  const FileBuiltInDictCache();

  static final _md5 = RegExp(r'^[0-9a-f]{32}$');

  Future<io.File?> _file(String md5) async {
    // The name is a path segment, and it came off a device.
    if (!_md5.hasMatch(md5)) return null;
    final support = await getApplicationSupportDirectory();
    return io.File(pathJoin([support.path, 'key_dict_cache', md5]));
  }

  @override
  Future<List<int>?> get(String md5) async {
    try {
      final file = await _file(md5);
      if (file == null || !await file.exists()) return null;
      return await file.readAsBytes();
    } catch (e) {
      LogService.caught('[KeyDict] reading the cached copy $md5 failed: $e');
      return null;
    }
  }

  @override
  Future<void> put(String md5, List<int> bytes) async {
    try {
      final file = await _file(md5);
      if (file == null) return;
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes, flush: true);
    } catch (e) {
      LogService.caught('[KeyDict] keeping a copy under $md5 failed: $e');
    }
  }
}
