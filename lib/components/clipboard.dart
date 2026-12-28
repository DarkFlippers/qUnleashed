import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../services/localization/l10n.dart';
import '../services/logging.dart';
import 'notification.dart';

/// Puts [text] on the clipboard and says so, or says why it did not go.
///
/// Copy-then-confirm was written out by hand at five places before this, and
/// had drifted: two raise the toast without a type, two do not await the write
/// at all. None of them reports a failure — the write is awaited inside a
/// callback whose own future is discarded, so a PlatformException becomes an
/// unhandled async error and the only signal is a toast that never appears.
///
/// That matters most where the payload is largest. Android carries a clipboard
/// write over a Binder transaction capped near a megabyte, so a big enough
/// text throws rather than truncating — and the biggest thing anyone copies is
/// the thing most worth having.
///
/// The failure is kept at `caught` with the length that was refused, since
/// the toast is gone in two seconds and the length is most of the diagnosis.
/// [failedMessage] replaces the toast's sentence, for a caller that has
/// something better to offer than the reason; it is given the reason.
///
/// Not in `share.dart`, which is a leaf over `dart:io` and `pasteboard`:
/// putting this beside it would make every caller of `copyFileToClipboard`
/// drag in the notification overlay and the localization table.
///
/// Tells whether it went, for a caller that takes the text away afterwards.
Future<bool> copyTextToClipboard(
  BuildContext context,
  String text, {
  String? message,
  String Function(String reason)? failedMessage,
  QNotificationType type = QNotificationType.good,
}) async {
  final copied = await tryCopy(
    context,
    '${text.length} characters',
    () => Clipboard.setData(ClipboardData(text: text)),
    failedMessage: failedMessage,
  );
  if (copied && context.mounted) {
    context.showNotification(message ?? context.l10n.commonCopied, type: type);
  }
  return copied;
}

/// Runs [copy], which puts something on the clipboard, and says why when that
/// failed. Tells whether it went.
///
/// Says nothing when it did: for the text editor, where the system's own copy
/// is silent too. [what] is for the log, after "copying".
Future<bool> tryCopy(
  BuildContext context,
  String what,
  Future<void> Function() copy, {
  String Function(String reason)? failedMessage,
}) async {
  try {
    await copy();
    return true;
  } catch (e, st) {
    LogService.caught(
      '[Clipboard] copying $what failed: ${LogService.describe(e, st)}',
    );
    if (context.mounted) {
      final reason = failureReason(e);
      context.showNotification(
        failedMessage?.call(reason) ?? context.l10n.commonCopyFailed(reason),
        type: QNotificationType.error,
      );
    }
    return false;
  }
}

/// The text on the clipboard, or null once it has said why that could not be
/// read. Empty when there is none.
///
/// Windows refuses a read while another program holds the clipboard. Trying
/// again usually works, so it is worth saying. #224
///
/// [area] is for the log.
Future<String?> readClipboardText(BuildContext context, String area) async {
  try {
    return (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
  } catch (e, st) {
    LogService.caught(
      '$area reading the clipboard failed: ${LogService.describe(e, st)}',
    );
    if (context.mounted) {
      context.showNotification(
        context.l10n.cliPasteFailed(failureReason(e)),
        type: QNotificationType.error,
      );
    }
    return null;
  }
}
