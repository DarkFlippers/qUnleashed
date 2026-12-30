import 'dart:async';

import 'package:android_file_picker/android_file_picker.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';

import '../guarded.dart';
import '../logging.dart';
import 'service.dart';

/// For the `pickFiles` whose answer goes to [PickedFiles.open]: on Android the
/// plugin hands over each chosen document as it is.
///
/// Without it the plugin copies them itself, leaves out one it cannot read, and
/// does not say so: five files are chosen, four come back. #354
const AndroidOptions pickedAsTheyAre = FilePickerAndroidOptions(
  safOptions: AndroidSAFOptions(copyToCache: false),
);

/// The files of a pick, where Dart can open them.
class PickedFiles {
  PickedFiles._(this.paths, this.unreadable, this._copies);

  /// Copies what Android picked into the app's cache. Anywhere else a picked
  /// file has a path already.
  ///
  /// [picked] has to come from a `pickFiles` with [pickedAsTheyAre]. Without
  /// it, Android has left out what it could not read, and nothing here can tell.
  static Future<PickedFiles> open(List<PlatformFile> picked) async {
    final paths = <String>[];
    final unreadable = <String>[];
    final copies = <CopiedFile>[];
    final causes = <String>{};
    for (final file in picked) {
      if (file.path case final path?) {
        paths.add(path);
        continue;
      }
      try {
        // `xFile.path` is the address as Android spelled it. `file.uri` is not:
        // a `Uri` puts the host in small letters, and OneDrive's has capitals,
        // so Android would not find it.
        final copy = await IncomingFiles.copyPicked(
          file.xFile.path,
          name: file.name,
        );
        copies.add(copy);
        paths.add(copy.path);
      } catch (e, st) {
        unreadable.add(file.name);
        causes.add(e is PlatformException ? e.code : '${e.runtimeType}');
        if (e is! PlatformException && e is! TimeoutException) {
          // Not the document's fault, but this app's.
          recordFailure('[PickedFiles] copying a picked file', e, st);
        }
      }
    }
    if (unreadable.isNotEmpty) {
      // By type alone: a file's name is the user's, and stays out of the log.
      LogService.caught(
        '[PickedFiles] could not read ${unreadable.length} of '
        '${picked.length}: ${causes.join(', ')}',
      );
    }
    return PickedFiles._(paths, unreadable, copies);
  }

  final List<String> paths;

  /// The names of the files that could not be read.
  final List<String> unreadable;

  final List<CopiedFile> _copies;

  /// Deletes the copies, once nothing needs [paths] any more. Never rejects.
  Future<void> release() async {
    for (final copy in _copies) {
      await copy.release();
    }
  }
}
