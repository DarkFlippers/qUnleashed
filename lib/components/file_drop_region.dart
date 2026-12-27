import 'dart:async';
import 'dart:io' as io;

import 'package:flutter/material.dart';
import 'package:super_clipboard/super_clipboard.dart';
import 'package:super_drag_and_drop/super_drag_and_drop.dart';

import '../pages/archive/widgets/drag_source.dart';
import '../services/guarded.dart';
import '../services/logging.dart';
import '../services/storage/paths.dart';
import '../theme/theme.dart';
import 'drag_and_drop_gate.dart';
import 'path.dart';

/// Accepts files dragged in from other applications and hands them over as
/// local paths: a dropped path as it is, anything else written to a scratch
/// folder first.
class FileDropRegion extends StatefulWidget {
  const FileDropRegion({
    super.key,
    this.label,
    required this.onFiles,
    required this.child,
    this.overlayMargin = const EdgeInsets.all(3),
    this.overlayRadius = 6,
  });

  /// The overlay's text, under its icon. Null draws the icon alone - for a
  /// child dense enough that a paragraph would cover it, whose consumer
  /// passes the shape parameters below and gets the outline and the icon.
  final String? label;

  /// The dropped files that could be read, and how many could not - read,
  /// or saved to the scratch folder. The callback this widget had when the
  /// files were dropped is the one called, even if it has another by the time
  /// they are read: it knows the folder they were dropped in.
  final void Function(List<String> localPaths, int unreadable) onFiles;
  final Widget child;

  /// How far the overlay is inset from the region's bounds, and how round its
  /// corners are - so the feedback traces the shape of the thing it sits on
  /// rather than the region's own rectangle.
  ///
  /// The defaults fit the archive page, whose body is the whole screen and
  /// wants a frame slightly inside it. The firmware card passes `FlipperPageCard`'s
  /// own margin and radius, so the outline traces the visible card - and the
  /// region's bounds include the card's horizontal margin, which would put a
  /// zero-inset frame 14 px wide of it.
  final EdgeInsets overlayMargin;
  final double overlayRadius;

  @override
  State<FileDropRegion> createState() => _FileDropRegionState();
}

class _FileDropRegionState extends State<FileDropRegion> {
  bool _over = false;

  void _setOver(bool value) {
    if (_over == value || !mounted) return;
    setState(() => _over = value);
  }

  bool _fromHere(DropSession session) =>
      session.items.any((item) => isOwnDragItem(item.localData));

  DropOperation _onDropOver(DropOverEvent event) {
    final accept =
        !_fromHere(event.session) &&
        event.session.allowedOperations.contains(DropOperation.copy);
    _setOver(accept);
    return accept ? DropOperation.copy : DropOperation.none;
  }

  // Every read is started before this returns: the platform holds the drop
  // open only until then, and a reader asked afterwards has nothing to read.
  Future<void> _performDrop(PerformDropEvent event) async {
    _setOver(false);
    if (_fromHere(event.session)) return;
    final onFiles = widget.onFiles;
    // Made when the first copy needs it, so its future is awaited from the
    // start: one made up front would fail with no listener if every read did.
    Future<io.Directory>? scratch;
    Future<io.Directory> scratchDir() => scratch ??= droppedFilesDirectory();
    final paths = <Future<String?>>[
      for (final item in event.session.items)
        if (item.dataReader case final reader?)
          if (reader.canProvide(Formats.fileUri))
            _droppedPath(reader)
          else
            _materialize(reader, scratchDir),
    ];
    if (paths.isEmpty) return;
    unawaited(
      guarded('[FileManager] receive drop', () async {
        final results = await Future.wait(paths);
        final local = results.nonNulls.toList();
        // Counted and handed on, for the page to report with the upload's
        // outcome - see `_upload`. QUNLEASHED-48.
        if (mounted) onFiles(local, results.length - local.length);
      }),
    );
  }

  Future<String?> _droppedPath(DataReader reader) {
    final done = Completer<String?>();
    final progress = reader.getValue<Uri>(
      Formats.fileUri,
      (uri) {
        if (!done.isCompleted) done.complete(_localPath(uri));
      },
      onError: (e) {
        LogService.warn('[FileManager] dropped item unreadable: $e');
        if (!done.isCompleted) done.complete(null);
      },
    );
    return _settled(progress, done);
  }

  /// The local path of a dropped [uri], or null when it has none.
  ///
  /// Never throws: a throw from the read callback never completes the read,
  /// and the whole drop then waits on it for good.
  static String? _localPath(Uri? uri) {
    // Null where the format is read from a URI list (Android, Linux) and the
    // URI is not a file with a local path: a link dragged from a browser, or
    // a file URI the reader rejects.
    if (uri == null) {
      LogService.warn('[FileManager] dropped item had no file URI');
      return null;
    }
    // A guard: the readers' decoders already reject what toFilePath cannot
    // convert (`_hasFilePath` in super_clipboard).
    try {
      return uri.toFilePath();
    } catch (e) {
      LogService.warn('[FileManager] dropped URI has no local path: $e');
      return null;
    }
  }

  /// [done]'s future, or an immediate null when the reader started no read.
  static Future<String?> _settled(
    ReadProgress? progress,
    Completer<String?> done,
  ) {
    if (progress != null) return done.future;
    LogService.warn('[FileManager] dropped item offered nothing to read');
    return Future.value();
  }

  Future<String?> _materialize(
    DataReader reader,
    Future<io.Directory> Function() scratch,
  ) {
    final done = Completer<String?>();
    final progress = reader.getFile(
      null,
      (file) async {
        try {
          final name =
              file.fileName ?? await reader.getSuggestedName() ?? 'file';
          final target = io.File(
            pathJoin([
              (await scratch()).path,
              sanitizePathSegment(basename(name)),
            ]),
          );
          final sink = target.openWrite();
          await sink.addStream(file.getStream());
          await sink.close();
          if (!done.isCompleted) done.complete(target.path);
        } catch (e) {
          LogService.warn('[FileManager] dropped file not saved: $e');
          if (!done.isCompleted) done.complete(null);
        }
      },
      onError: (e) {
        LogService.warn('[FileManager] dropped file unreadable: $e');
        if (!done.isCompleted) done.complete(null);
      },
    );
    return _settled(progress, done);
  }

  @override
  Widget build(BuildContext context) {
    return DragAndDropGate(
      wrap: (child) => DropRegion(
        formats: Formats.standardFormats,
        hitTestBehavior: HitTestBehavior.opaque,
        onDropOver: _onDropOver,
        onDropLeave: (_) => _setOver(false),
        onDropEnded: (_) => _setOver(false),
        onPerformDrop: _performDrop,
        child: child,
      ),
      child: Stack(children: [widget.child, _frame(context)]),
    );
  }

  Widget _frame(BuildContext context) {
    final colors = context.appColors;
    final label = widget.label;
    return Positioned.fill(
      child: IgnorePointer(
        child: AnimatedOpacity(
          opacity: _over ? 1 : 0,
          duration: const Duration(milliseconds: 120),
          child: Container(
            margin: widget.overlayMargin,
            decoration: BoxDecoration(
              color: colors.accent.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(widget.overlayRadius),
              border: Border.all(color: colors.accent, width: 2),
            ),
            alignment: Alignment.center,
            // The icon is always here: it is what the user's eye looks for
            // while a file hovers, and a frame alone leaves them watching an
            // outline and wondering whether the drop landed. The label stays
            // optional - a dense child, like the firmware card's, is covered
            // by an icon but not by a paragraph, and the archive page's
            // screen-sized body gets both.
            child: label == null
                ? Icon(
                    Icons.file_download_outlined,
                    size: 44,
                    color: colors.accent,
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.file_download_outlined,
                        size: 44,
                        color: colors.accent,
                      ),
                      const SizedBox(height: 10),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 24),
                        child: Text(
                          label,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}
