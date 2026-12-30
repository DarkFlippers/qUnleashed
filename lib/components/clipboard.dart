import 'dart:convert';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/widgets.dart';
import 'package:super_clipboard/super_clipboard.dart';

import '../services/localization/l10n.dart';
import '../services/logging.dart';
import 'notification.dart';

/// How much text, in utf8 bytes, still rides an Android clipboard write
/// inline.
///
/// Android carries the write over a Binder transaction capped near a
/// megabyte, and the cap is a per-device story - ROMs and pending
/// transactions move it - so the threshold sits a quarter under it rather
/// than at it: text within the cap goes the cheap way, as the text every
/// paste target wants, and text beyond it is provided lazily through
/// super_clipboard's content provider (`Formats.plainText.lazy`). Other
/// platforms have no Binder cap and always carry text inline.
const int kMaxInlineClipboardBytes = 768 * 1024;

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
/// the thing most worth having. Text over [kMaxInlineClipboardBytes] on
/// Android therefore does not ride the write inline: it is provided lazily,
/// and Android keeps a content URI served by the manifest's super_clipboard
/// data provider instead.
///
/// The failure is kept at `caught` with the length that was refused, since
/// the toast is gone in two seconds and the length is most of the diagnosis.
/// [failedMessage] replaces the toast's sentence, for a caller that has
/// something better to offer than the reason; it is given the reason.
///
/// Not in `share.dart`, which is a leaf over `dart:io` and `super_clipboard`:
/// putting this beside it would make every caller of `copyFileToClipboard`
/// drag in the notification overlay and the localization table.
Future<void> copyTextToClipboard(
  BuildContext context,
  String text, {
  String? message,
  String Function(String reason)? failedMessage,
  QNotificationType type = QNotificationType.good,
}) async {
  final clipboard = SystemClipboard.instance;
  if (clipboard == null) {
    // Firefox web, where the clipboard API is off by default: there is no
    // clipboard to write to, and the caller has no signal to read, so this
    // is named in the log the way share.dart's copyFileToClipboard does it.
    // No shipping target hits it.
    LogService.caught(
      '[Clipboard] no clipboard on this platform, '
      'not copying ${text.length} characters',
    );
    return;
  }
  try {
    final item = _itemFor(text);
    await clipboard.write([item]);
  } catch (e, st) {
    LogService.caught(
      '[Clipboard] copying ${text.length} characters failed: '
      '${LogService.describe(e, st)}',
    );
    if (context.mounted) {
      final reason = failureReason(e);
      context.showNotification(
        failedMessage?.call(reason) ?? context.l10n.commonCopyFailed(reason),
        type: QNotificationType.error,
      );
    }
    return;
  }
  if (!context.mounted) return;
  context.showNotification(message ?? context.l10n.commonCopied, type: type);
}

/// The clipboard item carrying [text]: inline while the write can hold it,
/// lazily on Android beyond its Binder cap.
///
/// Lazy text is `text/plain` served through the super_clipboard content
/// provider, so a paste target reads it as text rather than as a file path.
DataWriterItem _itemFor(String text) {
  final item = DataWriterItem();
  if (defaultTargetPlatform == TargetPlatform.android &&
      utf8.encode(text).length > kMaxInlineClipboardBytes) {
    item.add(Formats.plainText.lazy(() => text));
  } else {
    item.add(Formats.plainText(text));
  }
  return item;
}
