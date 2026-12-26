import 'dart:io' as io;

import 'package:super_clipboard/super_clipboard.dart';

import '../services/logging.dart';
import 'path.dart';

/// Only desktop clipboards carry file references; on mobile a pasted file URI
/// is meaningless, so callers fall back to the share sheet there.
///
/// The guard stays though super_clipboard's native layer would write a file
/// URL on iOS and Android too (`public.file-url`, `text/uri-list`): nothing
/// on mobile consumes a file reference pasted from another app, and the
/// callers key their fallback off the false. Removing it is a change to the
/// callers, not to this file.
bool get supportsClipboardFileUri =>
    io.Platform.isWindows || io.Platform.isLinux || io.Platform.isMacOS;

/// Copies the file at [path] to the system clipboard as a file reference
/// (paste-as-file on desktop). Returns false when the platform or the
/// clipboard cannot carry one.
Future<bool> copyFileToClipboard(String path) async {
  if (!supportsClipboardFileUri) return false;
  final clipboard = SystemClipboard.instance;
  if (clipboard == null) {
    // Firefox web, where the clipboard API is off by default. The caller
    // reads false exactly as before: share sheet, or "unavailable".
    LogService.caught(
      '[Share] no clipboard on this platform, not copying $path',
    );
    return false;
  }
  final file = io.File(path).absolute;
  final item = DataWriterItem(
    suggestedName: basename(file.path.replaceAll('\\', '/')),
  );
  item.add(Formats.fileUri(file.uri));
  try {
    await clipboard.write([item]);
    return true;
  } catch (_) {
    return false;
  }
}
