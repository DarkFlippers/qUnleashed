import 'package:flipperlib/flipperlib.dart' hide File;
import 'package:flutter/material.dart';

import '../components/format.dart';
import '../components/navigation.dart';
import '../components/path.dart';
import '../components/sensitive_surface.dart';
import '../services/incoming_file/content.dart';
import '../services/incoming_file/service.dart';
import '../services/localization/l10n.dart';
import '../services/logging.dart';
import '../theme/theme.dart';

/// Opens [file] where it belongs - the editor, or for a `.fap` the page that
/// installs it - or says why there is nothing to open. Completes when what it
/// opened is closed.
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
    case ReadableFile():
      await _open(context, file, client);
  }
}

Future<void> _open(
  BuildContext context,
  ReadableFile file,
  FlipperClient client,
) async {
  final folder = file.copy.parent;
  final (AppRoute, Object) page;
  try {
    final bytes = await file.copy.readAsBytes();
    switch (identifyIncoming(file.name, bytes)) {
      case ArchiveFile(:final name, :final category):
        final copy = await file.copy.rename(pathJoin([folder.path, name]));
        page = (
          AppRoute.incomingFile,
          IncomingFileArgs(
            localPath: copy.path,
            category: category,
            client: client,
          ),
        );
      case AppFile(:final name):
        await folder.delete(recursive: true);
        page = (
          AppRoute.installApp,
          InstallAppArgs(fileName: name, bytes: bytes),
        );
      case null:
        await folder.delete(recursive: true);
        if (!context.mounted) return;
        await _refuse(
          context,
          title: context.l10n.incomingUnsupportedTitle,
          name: file.name,
          reason: context.l10n.incomingUnsupported(
            incomingExtensions.join(', '),
          ),
        );
        return;
    }
  } catch (e) {
    // The app's own copy, so this is the phone: a full disk, a cache that was
    // cleared. By type, because the message holds the file's name.
    LogService.caught('[IncomingFile] could not open one: ${e.runtimeType}');
    if (!context.mounted) return;
    await _refuse(
      context,
      title: context.l10n.incomingUnreadableTitle,
      name: file.name,
      reason: context.l10n.incomingUnreadable,
    );
    return;
  }
  if (!context.mounted) return;
  await openRoute(context, page.$1, args: page.$2);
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
