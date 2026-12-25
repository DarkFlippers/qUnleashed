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
import '../../../services/storage/picker_memory.dart';
import '../browser/controller.dart';
import '../browser/widgets/replace_dialog.dart';
import '../browser/widgets/transfer_bar.dart';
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
    required this.name,
    required this.category,
  });

  /// The Flipper the file is uploaded to. ADR 0002.
  final FlipperClient client;

  /// The copy, alone in a folder of its own.
  final String localPath;

  /// What the file is called. The copy has a name of its own, which keeps this
  /// one out of paths, and so out of the log.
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
  late final io.File _copy = io.File(widget.localPath);

  /// Taken early, because an upload goes on when the page is closed, and how
  /// it went is said all the same.
  late OverlayState _overlay;
  Future<void> _lastSend = Future<void>.value();
  String? _saveFailure;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _overlay = Overlay.of(context, rootOverlay: true);
  }

  @override
  void dispose() {
    // What an upload sends is in the same folder.
    _lastSend.whenComplete(() => discardCopy(_copy));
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

  Future<void> _upload(Uint8List bytes) => _lastSend = guarded(
    '[IncomingFile] uploading',
    () => _send(bytes),
    onFailure: (e) => _say(
      l10n.fmUploadFailedCount(1, failureReason(e)),
      QNotificationType.error,
    ),
  );

  Future<void> _send(Uint8List bytes) async {
    if (!widget.client.isRpcReady) {
      await promptConnectDevice(context);
      if (!mounted || !widget.client.isRpcReady) return;
    }
    final name = await nameForFlipper(context, widget.name);
    if (name == null) return;

    // What is on screen, which need not be what is in the copy. In a folder
    // of its own, because the upload names the file after the local one.
    final outgoing = io.File(pathJoin([_copy.parent.path, 'upload', name]));
    await outgoing.parent.create(recursive: true);
    await outgoing.writeAsBytes(bytes, flush: true);
    if (!mounted) return;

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
      return;
    }
    if (result.failed > 0) {
      _say(
        l10n.fmUploadFailedCount(result.failed, _files.lastFailure ?? ''),
        QNotificationType.error,
      );
    } else if (!kept) {
      // Also when nothing was written, because the same file was there.
      _say(l10n.incomingUploaded(folder), QNotificationType.good);
    }
  }

  void _say(String message, QNotificationType type) {
    if (!_overlay.mounted) return;
    QNotification.showOn(_overlay, message: message, type: type);
  }

  @override
  Widget build(BuildContext context) => TextEditorPage(
    localPath: widget.localPath,
    title: widget.name,
    onSave: _saveToPhone,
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
