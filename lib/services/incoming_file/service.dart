import 'dart:io' as io;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../components/path.dart';
import '../../components/picked_file.dart' show readPickedFile;
import '../guarded.dart';
import '../logging.dart';

/// Files another app opened or shared with this one. This is the Dart half.
///
/// On a phone the other half copies each into the app's own storage:
/// `IncomingFileChannel.kt` on Android, `IncomingFiles.swift` on iOS. On a
/// computer it says where each one is: `incoming_file.cc` in the Linux runner,
/// `incoming_files.cpp` in the Windows one, `IncomingFiles.swift` in the macOS
/// one. On Android the same channel copies the documents the user picks for an
/// upload, see [copyPicked].
class IncomingFiles extends ChangeNotifier {
  /// Tells its listeners about each file that arrives. One that was there
  /// before the first of them, as on a cold start, waits for [take].
  IncomingFiles() {
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'arrived') throw MissingPluginException(call.method);
      notifyListeners();
    });
  }

  @visibleForTesting
  static const String channelName = 'qunleashed/incoming_file';

  static const MethodChannel _channel = MethodChannel(channelName);

  /// The next file, or null when there is none. Each is given out once.
  Future<IncomingFile?> take() async {
    final raw = await _channel.invokeMapMethod<String, Object?>('take');
    if (raw == null) return null;
    final name = raw['name'] as String?;
    final copy = raw['copy'] as String?;
    if (copy != null) return CopiedFile(name: name, path: copy);
    if (raw['path'] case final String path) return OriginalFile(path);
    if (raw['error'] == 'tooLarge') {
      return UnreadableFile(name: name, maxBytes: raw['maxBytes'] as int?);
    }
    // The kind of error and nothing else: a file's name is the user's, and
    // stays out of the log.
    LogService.caught('[IncomingFile] could not read one: ${raw['cause']}');
    return UnreadableFile(name: name);
  }

  /// Copies the picked document at [address], a `content://` URI as Android
  /// spelled it. The copy is called [name].
  ///
  /// Throws a [PlatformException] when it cannot be copied, with the type of
  /// the cause as its code. Throws a `TimeoutException` after a minute, which
  /// is what an app that sent a file has too: a cloud drive may download the
  /// document only now, or never answer. A copy that is made later than that is
  /// deleted when the app next starts.
  static Future<CopiedFile> copyPicked(
    String address, {
    required String name,
  }) async {
    final copy = await _channel
        .invokeMethod<String>('copyPicked', {'uri': address, 'name': name})
        .timeout(const Duration(minutes: 1));
    return CopiedFile(name: name, path: copy!);
  }
}

/// The largest file that is opened: the editor holds it in memory, and the
/// largest Flipper files are raw Sub-GHz captures of a few megabytes.
/// `IncomingFileChannel.kt` and the iOS `IncomingFiles.swift` refuse to copy more
/// of what another app sent. A document picked for an upload has no limit.
const int maxIncomingBytes = 32 * 1024 * 1024;

sealed class IncomingFile {
  const IncomingFile({required this.name});

  /// What the file is called. From another app that is any text at all, or
  /// null.
  final String? name;
}

/// A file that can be opened. A copy is this app's to delete and an original is
/// not, so each has a [release] of its own, and the code that opens a file does
/// not have to know.
sealed class OpenableFile extends IncomingFile {
  const OpenableFile({required super.name, required this.path});

  /// What the editor reads, and writes on Save. The folder it is in can be the
  /// user's, with anything in it, so nothing else is written or deleted there.
  final String path;

  /// What is in it. Throws a `PickedFileTooLarge` for more than
  /// [maxIncomingBytes].
  Future<Uint8List> read() => readPickedFile(path, limit: maxIncomingBytes);

  /// Whoever opened the file calls this when nothing needs it any more. Never
  /// rejects.
  Future<void> release();
}

/// A copy in this app's own storage, of a file another app sent or the user picked.
class CopiedFile extends OpenableFile {
  /// Only [IncomingFiles] makes one, because what [path] names is deleted.
  @visibleForTesting
  const CopiedFile({required super.name, required super.path});

  /// Deletes the copy and the folder it is alone in. When that fails, the
  /// platform's side does it the next time the app is started.
  @override
  Future<void> release() => guarded('[IncomingFile] deleting a copy', () async {
    final copy = io.File(path);
    if (!await copy.exists()) return;
    await copy.delete();
    // Not `recursive`: a folder that holds more is not one of ours.
    await copy.parent.delete();
  });
}

/// The user's own file, opened where it is, as on a computer. Save writes to
/// it, and nothing deletes it. `openIncomingFile` opens it.
class OriginalFile extends OpenableFile {
  /// [path] must be absolute. It can come from a second start of the app, whose
  /// working directory need not be this one's.
  OriginalFile(String path)
    : assert(io.File(path).isAbsolute),
      super(name: basename(path.replaceAll(r'\', '/')), path: path);

  @override
  Future<void> release() async {}
}

class UnreadableFile extends IncomingFile {
  const UnreadableFile({required super.name, this.maxBytes});

  /// The most that is taken, when the file was larger. Null when it could not
  /// be read for any other reason.
  final int? maxBytes;
}
