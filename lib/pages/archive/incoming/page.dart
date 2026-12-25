import 'dart:io' as io;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flipperlib/flipperlib.dart' hide File;
import 'package:flutter/material.dart';

import '../../../components/archive/category.dart';
import '../../../components/dialogs/connection.dart';
import '../../../components/dialogs/name.dart';
import '../../../components/filelist/sync_progress_bar.dart';
import '../../../components/notification.dart';
import '../../../components/path.dart';
import '../../../services/guarded.dart';
import '../../../services/localization/l10n.dart';
import '../../../services/logging.dart';
import '../../../services/storage/picker_memory.dart';
import '../../../theme/theme.dart';
import '../browser/controller.dart';
import '../browser/widgets/replace_dialog.dart';
import '../editor/page.dart';

/// The editor on a file another app opened or shared with this one.
///
/// The file is a copy in the app's cache, and is deleted when this closes: the
/// other app's file is not this one's to write to. So Save asks where on the
/// phone to put it, and the upload puts it on the Flipper.
class IncomingFilePage extends StatefulWidget {
  const IncomingFilePage({
    super.key,
    required this.client,
    required this.localPath,
    required this.category,
  });

  /// The Flipper the file is uploaded to. ADR 0002.
  final FlipperClient client;

  /// The copy, alone in a folder of its own.
  final String localPath;

  /// Whose folder on the Flipper it goes to.
  final ArchiveCategory category;

  @override
  State<IncomingFilePage> createState() => _IncomingFilePageState();
}

class _IncomingFilePageState extends State<IncomingFilePage> {
  late final FileManagerController _files = FileManagerController(
    client: widget.client,
  );
  late final io.File _copy = io.File(widget.localPath);
  late final String _name = basename(widget.localPath.replaceAll('\\', '/'));

  Future<void> _lastSend = Future<void>.value();
  String? _saveFailure;

  @override
  void dispose() {
    final folder = _copy.parent;
    final lastSend = _lastSend;
    guarded('[IncomingFile] deleting the copy', () async {
      // An upload still running goes on without this page, and reads the copy.
      await lastSend;
      if (await folder.exists()) await folder.delete(recursive: true);
    });
    _files.dispose();
    super.dispose();
  }

  Future<bool?> _saveToPhone(List<int> bytes) async {
    _saveFailure = null;
    try {
      final title = context.l10n.archiveSaveOne(_name);
      final start = await pickerStart(PickerPlace.disk);
      final saved = await FilePicker.saveFile(
        dialogTitle: title,
        fileName: _name,
        bytes: Uint8List.fromList(bytes),
        initialDirectory: start,
      );
      return saved == null ? null : true;
    } catch (e) {
      // By type: the message can hold the file's name.
      LogService.caught(
        '[IncomingFile] saving to the phone failed: ${e.runtimeType}',
      );
      _saveFailure = failureReason(e);
      return false;
    }
  }

  Future<void> _upload(List<int> bytes) => _lastSend = guarded(
    '[IncomingFile] uploading',
    () => _send(bytes),
    onFailure: (e) => _say(
      l10n.fmUploadFailedCount(1, failureReason(e)),
      QNotificationType.error,
    ),
  );

  Future<void> _send(List<int> bytes) async {
    if (!widget.client.isRpcReady) {
      await promptConnectDevice(context);
      if (!mounted || !widget.client.isRpcReady) return;
    }
    final name = await nameForFlipper(context, _name);
    if (name == null) return;

    // What is on screen, which need not be what is in the copy. In a folder
    // of its own, because the upload names the file after the local one.
    final outgoing = io.File(pathJoin([_copy.parent.path, 'upload', name]));
    await outgoing.parent.create(recursive: true);
    await outgoing.writeAsBytes(bytes, flush: true);

    final folder = widget.category.remoteDir;
    final ({int files, int failed}) result;
    try {
      result = await _files.uploadLocal(
        [outgoing.path],
        into: folder,
        createInto: true,
        resolve: _askReplace,
      );
    } on FlipperCancelledException catch (e) {
      // Only what the Flipper acknowledged: the file manager says no more
      // about a cancel either.
      if (_files.cancelAcknowledged(e)) {
        _say(l10n.fmTransferCancelled, QNotificationType.warning);
      }
      return;
    }
    if (result.failed > 0) {
      _say(
        l10n.fmUploadFailedCount(result.failed, _files.lastFailure ?? ''),
        QNotificationType.error,
      );
    } else if (result.files > 0) {
      _say(l10n.incomingUploaded(folder), QNotificationType.good);
    }
    // Neither: the user chose to keep the file that was there.
  }

  void _say(String message, QNotificationType type) {
    if (mounted) context.showNotification(message, type: type);
  }

  Future<ConflictResolution?> _askReplace(
    String destination,
    int items,
    List<FileConflict> conflicts,
  ) {
    if (!mounted) return Future.value();
    return ReplaceFilesDialog.show(
      context,
      destination: destination,
      items: items,
      conflicts: conflicts,
    );
  }

  @override
  Widget build(BuildContext context) => TextEditorPage(
    localPath: widget.localPath,
    onSave: _saveToPhone,
    onSaveFailureReason: () => _saveFailure,
    onUpload: _upload,
    status: ListenableBuilder(
      listenable: _files,
      builder: (context, _) {
        final label = _files.transferLabel;
        if (label == null) return const SizedBox.shrink();
        final cancelling = _files.cancelRequested;
        return SyncProgressBar(
          icon: Icons.upload_rounded,
          label: cancelling ? context.l10n.fmCancelling : label,
          progress: _files.transferProgress,
          color: context.appColors.accent,
          onCancel: cancelling ? null : _files.cancelTransfer,
        );
      },
    ),
  );
}
