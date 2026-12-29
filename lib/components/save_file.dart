import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/widgets.dart';

import '../services/localization/l10n.dart';
import '../services/logging.dart';
import '../services/storage/picker_memory.dart';
import 'notification.dart';

/// Saves [bytes] to a file the user picks, and says how it went.
///
/// Never throws: a failure is logged at `caught` under [logTag] and shown as
/// [failedMessage] with the reason a person can act on. A cancelled picker says
/// nothing at all, and nor does a save when [savedMessage] is null.
Future<void> saveToPickedFile(
  BuildContext context, {
  required Uint8List bytes,
  required String fileName,
  required String dialogTitle,
  required String failedMessage,
  required String logTag,
  String? savedMessage,
}) async {
  try {
    final start = await pickerStart(PickerPlace.disk);
    if (!context.mounted) return;
    final savedTo = await FilePicker.saveFile(
      dialogTitle: dialogTitle,
      fileName: fileName,
      bytes: bytes,
      initialDirectory: start,
    );
    // Every platform's picker has written the bytes by the time it answers.
    if (savedTo == null) return;
    // Android answers with a `content:` one, which is no folder to open in.
    if (savedTo.scheme == 'file') {
      await rememberPickedFile(PickerPlace.disk, savedTo.toFilePath());
    }
    if (savedMessage != null && context.mounted) {
      context.showNotification(savedMessage, type: QNotificationType.good);
    }
  } catch (e, st) {
    LogService.caught('$logTag save failed: ${LogService.describe(e, st)}');
    if (context.mounted) {
      context.showNotification(
        l10n.fmFailedBecause(failedMessage, failureReason(e)),
        type: QNotificationType.error,
      );
    }
  }
}
