import 'dart:io' as io;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../logging.dart';

/// Files another app opened or shared with this one: the Dart half of
/// `IncomingFileChannel.kt`, which copies each into the app's cache.
///
/// Android only. `main.dart` builds one there and nowhere else.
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
    final path = raw['path'] as String?;
    if (path != null) return ReadableFile(name: name, copy: io.File(path));
    if (raw['error'] == 'tooLarge') {
      return UnreadableFile(name: name, maxBytes: raw['maxBytes'] as int?);
    }
    // The type of what was thrown and nothing else: a file's name is the
    // user's, and stays out of the log.
    LogService.caught('[IncomingFile] could not read one: ${raw['cause']}');
    return UnreadableFile(name: name);
  }
}

sealed class IncomingFile {
  const IncomingFile({required this.name});

  /// What the app that sent it calls it: any text at all, or null.
  final String? name;
}

/// One that is in the app's cache now.
class ReadableFile extends IncomingFile {
  const ReadableFile({required super.name, required this.copy});

  /// Alone in a folder of its own, which whoever opens it deletes.
  final io.File copy;
}

class UnreadableFile extends IncomingFile {
  const UnreadableFile({required super.name, this.maxBytes});

  /// The most that is taken, when the file was larger. Null when the app that
  /// sent it did not let it be read.
  final int? maxBytes;
}
