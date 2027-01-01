import 'dart:io' as io;

import 'package:flutter/widgets.dart';

import '../../../components/archive/models/key.dart';
import '../../../components/notification.dart';
import '../../../services/localization/l10n.dart';
import '../../../services/logging.dart';
import 'controller.dart';
import 'failure_toast.dart';

/// The bytes of [k]: its local copy, or the connected Flipper's when there
/// is no copy or it cannot be read.
///
/// Null bytes come with the reason of the last read that ran, if one did.
/// [ArchiveController.lastFailure] is looked at only after `readKeyBytes`,
/// which clears it: before that it is an earlier action's, and a stale
/// excuse on a fresh message is worse than no excuse at all. #110.
Future<({List<int>? bytes, String? reason})> readKeyCopy(
  ArchiveController controller,
  ArchiveKey k,
) async {
  String? reason;
  if (k.hasLocalFile) {
    try {
      final file = io.File(k.localPath!);
      if (await file.exists()) {
        return (bytes: await file.readAsBytes(), reason: null);
      }
    } on io.FileSystemException catch (e) {
      // Logged even when the Flipper's copy is used instead, because nothing
      // on screen says that this one could not be read.
      LogService.warn('[Archive] local ${k.remotePath} unreadable: $e');
      reason = failureReason(e);
    }
  }
  if (!k.onDevice || !controller.isConnected) {
    return (bytes: null, reason: reason);
  }
  final bytes = await controller.readKeyBytes(k);
  return (bytes: bytes, reason: controller.lastFailure);
}

/// [readKeyCopy], telling the user when there is nothing to go on with.
Future<List<int>?> readKeyOrSay(
  BuildContext context,
  ArchiveController controller,
  ArchiveKey k,
) async {
  final (:bytes, :reason) = await readKeyCopy(controller, k);
  if (bytes == null && context.mounted) {
    context.showNotification(
      withArchiveReason(
        context,
        context.l10n.archiveCouldNotRead(k.fileName),
        reason,
      ),
      type: QNotificationType.error,
    );
  }
  return bytes;
}
