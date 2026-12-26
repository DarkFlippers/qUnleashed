import 'dart:io' as io;
import 'dart:typed_data';

import 'package:super_clipboard/super_clipboard.dart';

import '../../../../components/path.dart';
import '../../../../components/share.dart';
import '../../../../services/logging.dart';
import '../../../../services/storage/paths.dart';

Future<void> copyScreenshotToClipboard(Uint8List png) async {
  final clipboard = SystemClipboard.instance;
  if (clipboard == null) {
    // Firefox web, where the clipboard API is off by default. There is no
    // value to hand the caller's catch, so the write simply does not happen
    // and the only record is the kept line.
    LogService.caught(
      '[Remote] no clipboard on this platform, not copying screenshot',
    );
    return;
  }
  final item = DataWriterItem();
  item.add(Formats.png(png));
  await clipboard.write([item]);
}

Future<String> saveScreenshotToAppStorage(Uint8List png) async {
  final fileName =
      'flipper_screenshot_${DateTime.now().millisecondsSinceEpoch}.png';
  final dir = await appScreenshotsDirectory();
  await dir.create(recursive: true);
  final file = io.File(pathJoin([dir.path, fileName]));
  await file.writeAsBytes(png, flush: true);
  return file.path;
}

/// Saves a GIF to the app recordings directory and returns the full file path.
Future<String> saveGifToAppStorage(Uint8List gif) async {
  final fileName =
      'flipper_recording_${DateTime.now().millisecondsSinceEpoch}.gif';
  final dir = await appRecordingsDirectory();
  await dir.create(recursive: true);
  final file = io.File(pathJoin([dir.path, fileName]));
  await file.writeAsBytes(gif, flush: true);
  return file.path;
}

/// Copies the GIF file at [filePath] to the system clipboard as a file
/// reference (paste-as-file on desktop, no-op on mobile).
///
/// Returns whether the copy happened. [copyFileToClipboard] swallows a failed
/// write into `false` - it never throws - so the caller has to read the
/// boolean or the failure leaves no trace at all.
Future<bool> copyGifFileToClipboard(String filePath) =>
    copyFileToClipboard(filePath);
