import 'dart:io' as io;

import 'package:flipperlib/flipperlib.dart' hide File;
import 'package:flutter/foundation.dart' show Uint8List;
import 'package:flutter/material.dart';

import '../components/format.dart';
import '../components/navigation.dart';
import '../components/notification.dart';
import '../components/picked_file.dart' show PickedFileTooLarge;
import '../components/sensitive_surface.dart';
import '../services/guarded.dart';
import '../services/incoming_file/content.dart';
import '../services/incoming_file/service.dart';
import '../services/localization/l10n.dart';
import '../services/logging.dart';
import '../theme/theme.dart';

/// The originals that are open in an editor. A second editor on one would have
/// the text from before a save in the first, and its own Save would bring that
/// back.
final Set<String> _openOriginals = {};

/// Opens [file] where it belongs - the editor, or for a `.fap` the page that
/// installs it - or says why there is nothing to open. Completes when what it
/// opened is closed and [file] is released, which deletes a copy.
Future<void> openIncomingFile(
  BuildContext context,
  IncomingFile file,
  FlipperClient client,
) async {
  switch (file) {
    case UnreadableFile(:final name, :final maxBytes):
      await _refuse(
        context,
        title: context.l10n.incomingUnreadableTitle,
        name: name,
        reason: maxBytes == null
            ? context.l10n.incomingUnreadable
            : context.l10n.incomingTooLarge(formatBytes(maxBytes)),
      );
    case OpenableFile():
      try {
        await _open(context, file, client);
      } finally {
        await file.release();
      }
  }
}

Future<void> _open(
  BuildContext context,
  OpenableFile file,
  FlipperClient client,
) async {
  final Uint8List bytes;
  final IncomingContent? content;
  String? original;
  try {
    bytes = await file.read();
    if (file is OriginalFile) original = await _identify(file.path);
    content = identifyIncoming(file.name, bytes);
  } on PickedFileTooLarge catch (e) {
    if (!context.mounted) return;
    return _refuse(
      context,
      title: context.l10n.incomingUnreadableTitle,
      name: file.name,
      reason: context.l10n.incomingTooLarge(formatBytes(e.limit)),
    );
  } catch (e, st) {
    if (e is io.FileSystemException) {
      // By type: the message has the path in it. A copy can be gone because the
      // cache was cleared. An original can be gone too, or the user may have no
      // right to read it.
      LogService.caught('[IncomingFile] could not open one: ${e.runtimeType}');
    } else {
      recordFailure('[IncomingFile] telling what a file is', e, st);
    }
    if (!context.mounted) return;
    return _refuse(
      context,
      title: context.l10n.incomingUnreadableTitle,
      name: file.name,
      reason: switch (file) {
        CopiedFile() => context.l10n.incomingUnreadable,
        OriginalFile() => context.l10n.fmFailedBecause(
          context.l10n.editorReadFailed,
          failureReason(e),
        ),
      },
    );
  }
  if (!context.mounted) return;
  switch (content) {
    case ArchiveFile(:final name, :final category):
      if (original != null && !_openOriginals.add(original)) {
        context.showNotification(
          context.l10n.incomingAlreadyOpen,
          type: QNotificationType.info,
        );
        return;
      }
      try {
        await openRoute(
          context,
          AppRoute.incomingFile,
          args: IncomingFileArgs(
            file: file,
            name: name,
            category: category,
            client: client,
          ),
        );
      } finally {
        _openOriginals.remove(original);
      }
    case AppFile(:final name):
      await openRoute(
        context,
        AppRoute.installApp,
        args: InstallAppArgs(fileName: name, bytes: bytes),
      );
    case null:
      await _refuse(
        context,
        title: context.l10n.incomingUnsupportedTitle,
        name: file.name,
        reason: context.l10n.incomingUnsupported(incomingExtensions.join(', ')),
      );
  }
}

/// One name for a file however it is reached, such as through a link.
Future<String> _identify(String path) async {
  try {
    return await io.File(path).resolveSymbolicLinks();
  } on io.FileSystemException catch (e) {
    // Windows cannot say on some virtual drives, where the file opens all the
    // same.
    LogService.caught(
      '[IncomingFile] could not resolve a path: ${e.runtimeType}',
    );
    return path;
  }
}

Future<void> _refuse(
  BuildContext context, {
  required String title,
  required String? name,
  required String reason,
}) => showDialog<void>(
  context: context,
  builder: (context) {
    final colors = context.appColors;
    return AlertDialog(
      title: Text(title, style: TextStyle(color: colors.dialogText)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (name != null && name.isNotEmpty) ...[
            SensitiveText(
              name,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.dialogText,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
          ],
          Text(reason, style: TextStyle(color: colors.dialogText)),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(
            context.l10n.commonOk,
            style: TextStyle(color: colors.accent),
          ),
        ),
      ],
    );
  },
);
