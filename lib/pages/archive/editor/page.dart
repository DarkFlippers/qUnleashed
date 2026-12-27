import '../../../services/localization/l10n.dart';

import 'dart:async' show unawaited;
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:qunleashed/components/appbar.dart';
import 'package:re_editor/re_editor.dart';

import '../../../components/dialogs/confirm.dart';
import '../../../components/notification.dart';
import '../../../components/path.dart';
import '../../../services/guarded.dart';
import '../../../services/logging.dart';
import '../../../services/storage/overwrite.dart';
import '../../../theme/theme.dart';
import 'document.dart';
import 'find_panel.dart';
import 'hex/binary.dart';
import 'hex/document.dart';
import 'hex/editor.dart';
import 'hex/find.dart';
import 'line_numbers.dart';
import 'style.dart';
import 'syntax.dart';
import 'toolbar.dart';
import '../../devices/device_scope.dart';

enum EditorMode { text, hex }

class TextEditorPage extends StatefulWidget {
  const TextEditorPage({
    super.key,
    required this.localPath,
    this.keepPathOutOfLog = false,
    this.title,
    this.onSave,
    this.onSaveFailureReason,
    this.onRun,
    this.onUpload,
    this.status,
  });

  final String localPath;

  /// For a file from outside this app: its path can hold private things, such
  /// as the user's name, so a failure is logged by its type alone.
  final bool keepPathOutOfLog;
  final String? title;

  /// Puts the saved bytes where they belong, and answers whether it did. A
  /// null answer is neither: the user was asked something and backed out, so
  /// the page stays as it is and says nothing. Without this, writing
  /// [localPath] is the whole save.
  final Future<bool?> Function(Uint8List bytes)? onSave;

  /// Why the last [onSave] returned false, read straight after it did. Not
  /// asked when [localPath] could not be written: the editor knows that itself.
  ///
  /// A callback rather than a return value because the writer that knows the
  /// reason is a controller the editor does not have, and `onSave`'s bool is
  /// the shape every caller already passes. The same arrangement as
  /// `sendFailureReason` in the infrared file page. #110.
  final String? Function()? onSaveFailureReason;
  final VoidCallback? onRun;

  /// Sends what is on screen, saved or not, to the Flipper, and answers whether
  /// the Flipper has it now. It shows its own messages, so the editor shows
  /// none, and it never rejects.
  final Future<bool> Function(Uint8List bytes)? onUpload;

  /// Drawn under the title bar: how an upload is going.
  final Widget? status;

  @override
  State<TextEditorPage> createState() => _TextEditorPageState();
}

class _TextEditorPageState extends State<TextEditorPage> {
  final CodeLineEditingController _controller = CodeLineEditingController();
  late final CodeFindController _find = CodeFindController(_controller);

  late final String _name;
  late final CodeHighlightTheme _highlightTheme;

  EditorDocument? _doc;
  HexDocument? _hexDoc;
  HexFindController? _hexFind;
  EditorMode _mode = EditorMode.text;
  TextLineBreak _lineBreak = TextLineBreak.lf;
  bool _loading = true;
  bool _saving = false;
  bool _uploading = false;
  String? _error;

  /// What is on screen counts as changed, whatever the document says. A switch
  /// between text and hex makes a new document, which starts as unchanged. And
  /// the document compares with what was there before a save, which is gone when
  /// the save has replaced it.
  bool _changedBefore = false;

  /// The [_content] that the Flipper has, from the last upload.
  Object? _uploaded;

  /// The question of [_askToLeave] that was opened last.
  Route<dynamic>? _question;

  @override
  void initState() {
    super.initState();
    _name = widget.title ?? basename(widget.localPath.replaceAll('\\', '/'));
    _highlightTheme = editorHighlightTheme(_name);
    _controller.addListener(_onCodeChanged);
    _load();
  }

  @override
  void dispose() {
    _controller.removeListener(_onCodeChanged);
    _find.dispose();
    _controller.dispose();
    _doc?.dispose();
    _disposeHex();
    super.dispose();
  }

  void _disposeHex() {
    _hexFind?.dispose();
    _hexDoc?.dispose();
    _hexFind = null;
    _hexDoc = null;
  }

  void _openHex(List<int> bytes) {
    _disposeHex();
    final document = HexDocument(bytes);
    _hexDoc = document;
    _hexFind = HexFindController(document);
    _mode = EditorMode.hex;
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    List<int>? bytes;
    String? reason;
    try {
      bytes = await Future(() => io.File(widget.localPath).readAsBytesSync());
    } catch (e) {
      // The panel below renders the reason. A file that is gone and one the
      // platform will not hand over used to read the same on screen, and the
      // difference lived only in a release build's silence - which §5 is the
      // answer to: `caught` survives a release build and reaches the second
      // reader.
      reason = failureReason(e);
      LogService.caught(_failed('read', e));
    }
    if (!mounted) return;
    final text = bytes == null ? null : textIn(bytes);
    setState(() {
      _loading = false;
      if (bytes == null) {
        final message = context.l10n.editorReadFailed;
        _error = reason == null
            ? message
            : context.l10n.fmFailedBecause(message, reason);
      } else if (text == null) {
        _openHex(bytes);
      } else {
        _showText(text);
      }
    });
    if (bytes != null && text == null && mounted) {
      context.showNotification(
        context.l10n.hexBinaryOpened,
        type: QNotificationType.info,
      );
    }
  }

  bool get _hasContent =>
      _mode == EditorMode.hex ? _hexDoc != null : _doc != null;

  /// Identifies what is on screen, to tell later whether it has changed. Equal
  /// values always mean the same contents. The same contents can have different
  /// values, such as after a change and an undo in hex.
  Object get _content => _mode == EditorMode.hex
      ? (_hexDoc, _hexDoc!.version)
      : (_doc, _controller.codeLines);

  /// Whether what is on screen may differ from what was last opened or saved.
  bool get _changed =>
      _changedBefore ||
      (_mode == EditorMode.hex ? _hexDoc!.isModified : _doc!.isModified);

  /// Whether closing the page could lose something: as far as the page knows,
  /// what is on screen is neither saved nor uploaded.
  bool get _unsaved => _hasContent && _changed && _content != _uploaded;

  /// Closes this page, and the question when that is open. Does nothing while
  /// another page is on top, because that one can have unsaved text too, or when
  /// this page is already closing.
  void _close([bool? saved]) {
    final navigator = Navigator.of(context);
    if (_question?.isCurrent ?? false) navigator.pop();
    if (ModalRoute.of(context)?.isCurrent ?? false) navigator.pop(saved);
  }

  Future<void> _askToLeave() async {
    final l10n = context.l10n;
    final answer = QConfirmDialog.show(
      context,
      title: l10n.keyDictsLeaveTitle,
      message: l10n.editorLeaveMessage,
      confirmLabel: l10n.keyDictsLeave,
      cancelLabel: l10n.keyDictsStay,
    );
    // Closes nothing: the first route it is given is the one on top.
    Navigator.of(context).popUntil((route) {
      _question = route;
      return true;
    });
    if (await answer && mounted) _close();
  }

  void _showText(String text) {
    _disposeHex();
    _doc?.dispose();
    _doc = EditorDocument.fromText(text);
    _lineBreak = _lineBreakOf(text);
    _mode = EditorMode.text;
    _controller.text = text;
    // The controller can be silent when it had this text already. The document
    // would then get its lines, and tell its listeners, while the editor is
    // built.
    _onCodeChanged();
  }

  /// Puts a new document on screen with [show], made from what is on screen now.
  /// The new document knows nothing of changes or uploads, so both are carried
  /// over.
  void _switchDocument(VoidCallback show) => setState(() {
    final changed = _changed;
    final uploaded = _content == _uploaded;
    show();
    _changedBefore = changed;
    _uploaded = uploaded ? _content : null;
  });

  /// Switches between the text editor and the hex table, carrying the current
  /// content over.
  Future<void> _toggleMode() async {
    final bytes = _bytes();
    if (_mode == EditorMode.hex) {
      String? text;
      try {
        text = utf8.decode(bytes);
      } on FormatException {
        final ok = await QConfirmDialog.show(
          context,
          title: context.l10n.hexNotTextTitle,
          message: context.l10n.hexNotTextMessage,
          confirmLabel: context.l10n.hexOpenAsText,
        );
        if (!ok) return;
        text = utf8.decode(bytes, allowMalformed: true);
      }
      if (!mounted) return;
      final decoded = text;
      _switchDocument(() => _showText(decoded));
      return;
    }
    _switchDocument(() {
      _find.close();
      _openHex(bytes);
    });
  }

  /// What the log gets when [localPath] could not be read or written.
  String _failed(String what, Object e) =>
      '[TextEditor] $what failed: '
      '${widget.keepPathOutOfLog ? e.runtimeType : e}';

  void _onCodeChanged() => _doc?.update(_controller.codeLines);

  /// The editor keeps LF internally, so the file is written back with the
  /// line break most of its lines came with. A lone `\r` counts only when the
  /// file has no `\n` at all: the Flipper ends a line at `\n`, so a file written
  /// back with `\r` alone would be one long line to it.
  static TextLineBreak _lineBreakOf(String text) {
    final all = '\n'.allMatches(text).length;
    if (all == 0 && text.contains('\r')) return TextLineBreak.cr;
    final crlf = '\r\n'.allMatches(text).length;
    return crlf * 2 > all ? TextLineBreak.crlf : TextLineBreak.lf;
  }

  void _toggleFind() {
    if (_mode == EditorMode.hex) {
      _hexFind!.toggle();
      return;
    }
    if (_find.value == null) {
      _find.findMode();
    } else {
      _find.close();
    }
  }

  /// What is on screen, as it would be written.
  Uint8List _bytes() => _mode == EditorMode.hex
      ? _hexDoc!.bytes
      : utf8.encode(_controller.codeLines.asString(_lineBreak));

  Future<void> _save() async {
    if (!_hasContent) return;
    final bytes = _bytes();
    final content = _content;
    final changedBefore = _changedBefore;
    setState(() {
      _saving = true;
      // From here on this save may replace what the document compares with. When
      // it breaks off midway, the Flipper has neither the old nor the new text.
      _changedBefore = true;
    });
    String? writeFailure;
    try {
      await Future(() => overwriteSync(io.File(widget.localPath), bytes));
    } catch (e) {
      // A local write fails for reasons worth knowing - a full disk, a file
      // gone read-only - and the notification below says which.
      LogService.warn(_failed('write', e));
      writeFailure = failureReason(e);
    }
    final written = writeFailure == null;
    final onSave = widget.onSave;
    final ok = written && onSave != null ? await onSave(bytes) : written;
    if (!mounted) return;
    // A save can take seconds, when it sends the file to the Flipper. What the
    // user typed during that time is not saved.
    final typedSince = _content != content;
    setState(() {
      _saving = false;
      // Nothing was replaced when the user cancelled, or when the file could not
      // be written: it has its old contents then.
      _changedBefore = ok == null || !written
          ? changedBefore
          : !ok || typedSince;
      if (ok != true || typedSince) return;
      if (_mode == EditorMode.hex) {
        _hexDoc!.markSaved();
      } else {
        _doc!.markSaved(_controller.codeLines);
      }
    });
    if (ok == null) return;
    final reason = ok
        ? null
        : writeFailure ?? widget.onSaveFailureReason?.call();
    context.showNotification(
      ok
          ? context.l10n.editorSaved
          : reason == null || reason.isEmpty
          ? context.l10n.editorSaveFailed
          : context.l10n.fmFailedBecause(context.l10n.editorSaveFailed, reason),
      type: ok ? QNotificationType.good : QNotificationType.error,
    );
    // With an upload beside it, saving is not all there is to do here.
    if (ok && !typedSince && widget.onUpload == null) _close(true);
  }

  Future<void> _upload(Future<bool> Function(Uint8List bytes) send) async {
    final content = _content;
    setState(() {
      _uploading = true;
      // From here on this upload may replace the one before.
      _uploaded = null;
    });
    final sent = await send(_bytes());
    if (!mounted) return;
    setState(() {
      _uploading = false;
      if (sent) _uploaded = content;
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final onUpload = widget.onUpload;
    final page = Scaffold(
      backgroundColor: colors.background,
      appBar: QPageAppBar(
        client: DeviceScope.clientOf(context),
        title: _name,
        titleIsName: true,
        backgroundColor: colors.accent,
        foregroundColor: colors.onAccent,
        actions: [
          if (widget.onRun != null)
            QPageAppBarAction(
              tooltip: context.l10n.editorRun,
              onPressed: _loading ? null : widget.onRun,
              icon: const Icon(Icons.play_arrow),
            ),
          QPageAppBarAction(
            tooltip: context.l10n.findFind,
            onPressed: (_loading || !_hasContent) ? null : _toggleFind,
            icon: const Icon(Icons.search),
          ),
          QPageAppBarAction(
            tooltip: _mode == EditorMode.hex
                ? context.l10n.hexShowAsText
                : context.l10n.hexShowAsHex,
            onPressed: (_saving || _loading || !_hasContent)
                ? null
                : _toggleMode,
            icon: Icon(
              _mode == EditorMode.hex
                  ? Icons.notes_rounded
                  : Icons.data_array_rounded,
            ),
          ),
          if (onUpload != null)
            QPageAppBarAction(
              tooltip: context.l10n.editorUpload,
              onPressed: (_uploading || _loading || !_hasContent)
                  ? null
                  : () => _upload(onUpload),
              icon: const Icon(Icons.upload_rounded),
            ),
          QPageAppBarAction(
            tooltip: context.l10n.commonSave,
            onPressed: (_saving || _loading || !_hasContent) ? null : _save,
            icon: _saving
                ? SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      color: colors.onAccent,
                      strokeWidth: 2,
                    ),
                  )
                : const Icon(Icons.save),
          ),
        ],
      ),
      body: widget.status == null
          ? _buildBody(colors)
          : Column(
              children: [
                widget.status!,
                Expanded(child: _buildBody(colors)),
              ],
            ),
    );
    // The builder is only for `canPop`, which changes as the user types.
    return ListenableBuilder(
      listenable: Listenable.merge([_doc, _hexDoc]),
      builder: (context, child) => PopScope(
        canPop: !_unsaved,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          unawaited(guarded('[TextEditor] asking to leave', _askToLeave));
        },
        child: child!,
      ),
      child: page,
    );
  }

  Widget _buildBody(QAppColors colors) {
    if (_loading) {
      return Center(child: CircularProgressIndicator(color: colors.accent));
    }
    final error = _error;
    if (error != null) {
      return Center(
        child: Text(error, style: TextStyle(color: colors.danger)),
      );
    }
    if (_mode == EditorMode.hex) {
      return HexEditor(document: _hexDoc!, find: _hexFind!);
    }
    final doc = _doc!;
    final root = _highlightTheme.theme['root'];
    return EditorSelectionMenuScope(
      builder: (toolbar) => CodeEditor(
        controller: _controller,
        findController: _find,
        autofocus: false,
        chunkAnalyzer: const NonCodeChunkAnalyzer(),
        padding: const EdgeInsets.symmetric(vertical: 12),
        style: CodeEditorStyle(
          fontSize: kEditorFontSize,
          fontHeight: kEditorLineHeight,
          fontFamily: kEditorFontFamily,
          textColor: root?.color,
          backgroundColor: root?.backgroundColor ?? colors.terminalBackground,
          cursorColor: colors.accent,
          selectionColor: colors.accent.withValues(alpha: 0.35),
          highlightColor: colors.accent.withValues(alpha: 0.55),
          codeTheme: _highlightTheme,
        ),
        indicatorBuilder:
            (context, editingController, chunkController, notifier) {
              return EditorLineNumbers(
                controller: editingController,
                notifier: notifier,
                document: doc,
              );
            },
        findBuilder: (context, controller, readOnly) => EditorFindPanel(
          controller: controller,
          readOnly: readOnly,
          background: colors.accent,
          foreground: colors.onAccent,
        ),
        toolbarController: toolbar,
      ),
    );
  }
}
