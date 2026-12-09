import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/widgets.dart';

import '../../../components/notification.dart';
import '../../../services/localization/l10n.dart';
import '../../../services/logging.dart';
import '../../../services/storage/picker_memory.dart';

/// Saves [text] to a file the user picks, and says how it went.
///
/// The device logs page and the CLI both save what they show this way. Never
/// throws: a failure is logged at `caught` under [logTag] and shown as
/// [failedMessage] with the reason a person can act on, and a cancelled
/// picker says nothing at all.
Future<void> saveTextToPickedFile(
  BuildContext context, {
  required String text,
  required String fileName,
  required String dialogTitle,
  required String savedMessage,
  required String failedMessage,
  required String logTag,
}) async {
  try {
    final bytes = utf8.encode(text);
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
    // Only a desktop answers with a `file:` URI, a folder the next picker can
    // open in.
    if (savedTo.scheme == 'file') {
      await rememberPickedFile(PickerPlace.disk, savedTo.toFilePath());
    }
    if (context.mounted) {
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

/// `<prefix>-20261207-153012.txt`, from the local time [at].
String stampedFileName(String prefix, DateTime at) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '$prefix-${at.year}${two(at.month)}${two(at.day)}'
      '-${two(at.hour)}${two(at.minute)}${two(at.second)}.txt';
}
