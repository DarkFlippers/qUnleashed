import 'dart:convert';
import 'dart:io' as io;

import 'package:flutter/widgets.dart';
import 'package:super_clipboard/super_clipboard.dart';

import '../services/localization/l10n.dart';
import '../services/logging.dart';
import '../services/storage/paths.dart';
import 'notification.dart';
import 'path.dart';

/// How much text, in utf8 bytes, still rides a clipboard write as text.
///
/// Android carries the write over a Binder transaction capped near a
/// megabyte, and the cap is a per-device story - ROMs and pending
/// transactions move it - so the threshold sits a quarter under it rather
/// than at it: text within the cap goes the cheap way, as the text every
/// paste target wants, and text beyond it goes the way the write can always
/// carry, as a file.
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
/// the thing most worth having. Text over [kMaxInlineClipboardBytes] therefore
/// does not ride the write at all: it is written to a file and the clipboard
/// carries a reference to it, the same shape `copyFileToClipboard` in
/// `share.dart` gives a file the user already has.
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
    final item = await _itemFor(text);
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

/// The clipboard item carrying [text]: the text itself while the write can
/// hold it, a reference to a file beyond that.
///
/// The file is the trade-off. A file reference is only useful to a paste
/// target that fetches files - on desktop, which is what
/// `supportsClipboardFileUri` in `share.dart` guards for - and a mobile
/// target may ignore it. But the alternative is not "text", it is the
/// Binder cap refusing the write outright: a file the target may drop beats
/// text the platform will not carry, and the file outlives the app exactly
/// as the clipboard buffer does.
Future<DataWriterItem> _itemFor(String text) async {
  if (utf8.encode(text).length <= kMaxInlineClipboardBytes) {
    final item = DataWriterItem();
    item.add(Formats.plainText(text));
    return item;
  }
  final dir = await copiedFilesDirectory();
  // No caller has a name context to offer - a CLI scrollback, a device
  // dump, a build failure report are not files anyone named - so the name
  // says what it is, and the timestamp keeps two copies from colliding.
  // `.txt` because the content is text and nothing else is known.
  final name = 'qunleashed-copy-${DateTime.now().microsecondsSinceEpoch}.txt';
  final file = io.File(pathJoin([dir.path, name]));
  await file.writeAsString(text);
  final item = DataWriterItem(suggestedName: name);
  item.add(Formats.fileUri(file.absolute.uri));
  return item;
}
