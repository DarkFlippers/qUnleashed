import 'dart:async' show unawaited;
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flipperlib/flipperlib.dart' hide File;
import 'package:flutter/material.dart';

import '../../../components/archive/category.dart';
import '../../../components/dialogs/connection.dart';
import '../../../components/dialogs/name.dart';
import '../../../components/notification.dart';
import '../../../components/path.dart';
import '../../../services/guarded.dart';
import '../../../services/incoming_file/service.dart';
import '../../../services/localization/l10n.dart';
import '../../../services/logging.dart';
import '../../../services/storage/paths.dart' show kUploadTempPrefix;
import '../../../services/storage/picker_memory.dart';
import '../browser/controller.dart';
import '../browser/widgets/replace_dialog.dart';
import '../browser/widgets/transfer_bar.dart';
import '../editor/page.dart';

/// The editor on a file from outside this app.
///
/// On a phone it is a copy in the app's own storage: the other app's file is not
/// this one's to write to. So Save asks where on the phone to put it. On a
/// computer it is the user's own file, and Save writes to that. Either way the
/// upload puts it on the Flipper.
class IncomingFilePage extends StatefulWidget {
  const IncomingFilePage({
    super.key,
    required this.client,
    required this.file,
    required this.name,
    required this.category,
  });

  /// The Flipper the file is uploaded to. ADR 0002.
  final FlipperClient client;

  final OpenableFile file;

  /// What the file is called on the Flipper. When the Flipper cannot store such
  /// a name, the user is asked for another.
  final String name;

  /// Decides the folder on the Flipper it goes to.
  final ArchiveCategory category;

  @override
  State<IncomingFilePage> createState() => _IncomingFilePageState();
}

class _IncomingFilePageState extends State<IncomingFilePage> {
  late final FileManagerController _files = FileManagerController(
    client: widget.client,
  );

  /// Taken early, because an upload goes on when the page is closed, and how
  /// it went is said all the same.
  late OverlayState _overlay;
  String? _saveFailure;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _overlay = Overlay.of(context, rootOverlay: true);
  }

  @override
  void dispose() {
    _files.dispose();
    super.dispose();
  }

  Future<bool?> _saveToPhone(Uint8List bytes) async {
    _saveFailure = null;
    try {
      final title = context.l10n.archiveSaveOne(widget.name);
      final start = await pickerStart(PickerPlace.disk);
      final saved = await FilePicker.saveFile(
        dialogTitle: title,
        fileName: widget.name,
        bytes: bytes,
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

  /// Uploads [bytes], and answers whether the Flipper has them now.
  Future<bool> _upload(Uint8List bytes) async {
    var sent = false;
    await guarded(
      '[IncomingFile] uploading',
      () async => sent = await _send(bytes),
      onFailure: (e) => _say(
        l10n.fmUploadFailedCount(1, failureReason(e)),
        QNotificationType.error,
      ),
    );
    return sent;
  }

  Future<bool> _send(Uint8List bytes) async {
    if (!widget.client.isRpcReady) {
      await promptConnectDevice(context);
      if (!mounted || !widget.client.isRpcReady) return false;
    }
    final name = await nameForFlipper(context, widget.name);
    if (name == null) return false;

    // What is on screen, which need not be what is in the file. The upload
    // names the file after the local one, so this has a folder of its own. Not
    // beside the file: the folder of an original is the user's, and a copy is
    // deleted when this page closes, which can be before the upload ends.
    final folder = await io.Directory.systemTemp.createTemp(kUploadTempPrefix);
    try {
      final outgoing = io.File(pathJoin([folder.path, name]));
      await outgoing.writeAsBytes(bytes, flush: true);
      return mounted && await _sendFile(outgoing);
    } finally {
      // Not waited for: the editor would get its answer only after the delete,
      // and until then Back would ask about text that is already on the Flipper.
      unawaited(
        guarded(
          '[IncomingFile] deleting the temporary file of an upload',
          () => folder.delete(recursive: true),
        ),
      );
    }
  }

  Future<bool> _sendFile(io.File outgoing) async {
    final folder = widget.category.remoteDir;
    final ask = ReplaceFilesDialog.resolver(context);
    var kept = false;
    final ({int files, int failed}) result;
    try {
      result = await _files.uploadLocal(
        [outgoing.path],
        into: folder,
        createInto: true,
        resolve: (destination, items, conflicts) async {
          final answer = await ask(destination, items, conflicts);
          kept =
              (answer?.choices.first.action ?? ConflictAction.skip) ==
              ConflictAction.skip;
          return answer;
        },
      );
    } on FlipperCancelledException catch (e) {
      // Only what the Flipper acknowledged: the file manager says no more
      // about a cancel either.
      if (_files.cancelAcknowledged(e)) {
        _say(l10n.fmTransferCancelled, QNotificationType.warning);
      }
      return false;
    }
    if (result.failed > 0) {
      _say(
        l10n.fmUploadFailedCount(result.failed, _files.lastFailure ?? ''),
        QNotificationType.error,
      );
      return false;
    }
    if (kept) return false;
    // Also when nothing was written, because the same file was there.
    _say(l10n.incomingUploaded(folder), QNotificationType.good);
    return true;
  }

  void _say(String message, QNotificationType type) {
    if (!_overlay.mounted) return;
    QNotification.showOn(_overlay, message: message, type: type);
  }

  @override
  Widget build(BuildContext context) => TextEditorPage(
    localPath: widget.file.path,
    title: widget.name,
    keepPathOutOfLog: true,
    onSave: switch (widget.file) {
      CopiedFile() => _saveToPhone,
      // The editor has written to the file itself, and that is the save.
      OriginalFile() => null,
    },
    onSaveFailureReason: () => _saveFailure,
    onUpload: _upload,
    status: ListenableBuilder(
      listenable: _files,
      builder: (context, _) => _files.transferring
          ? TransferBar(
              files: _files,
              label: context.l10n.fmUploadingOf(widget.name, 1, 1),
            )
          : const SizedBox.shrink(),
    ),
  );
}
