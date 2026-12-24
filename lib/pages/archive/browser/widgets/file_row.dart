import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../../services/guarded.dart';
import '../../../../services/localization/l10n.dart';
import '../../../../components/cancel_button.dart';
import '../../../../components/cardlist.dart';
import '../../../../components/format.dart';
import '../../../../components/icon.dart';
import '../../../../services/storage/fap_icons.dart' as icon_repo;
import '../../../../theme/theme.dart';
import '../../../../components/codec/fap/icon.dart';
import '../../widgets/actions_sheet.dart';
import '../../../../components/filelist/progress_fill.dart';
import '../share_remote_file.dart';
import '../controller.dart';
import 'file_type.dart';

/// Shared callbacks for a directory entry, threaded into both the list row and
/// the grid tile so the action set stays the same across view modes, but for
/// Rename, which needs the row's editor.
class FileEntryActions {
  const FileEntryActions({
    this.onDelete,
    this.onShare,
    this.onCopy,
    this.onCut,
    this.onDownload,
    this.onRename,
    this.onEmulate,
    this.hasExtensionApp = false,
    this.onEdit,
    this.onIndexIcon,
  });

  final VoidCallback? onDelete;
  final VoidCallback? onShare;
  final VoidCallback? onCopy;
  final VoidCallback? onCut;
  final VoidCallback? onDownload;

  /// For `.fap` files only: downloads the app and caches its embedded icon so
  /// it can be indexed and shown without re-fetching the whole binary later.
  final VoidCallback? onIndexIcon;

  /// Category capabilities surfaced for files that map to an archive category,
  /// so the file manager offers the same actions as the category pages.
  final VoidCallback? onEmulate;

  /// Whether [onEmulate] hands the file to another app
  /// (`ArchiveCategory.extensionApps`), which opens it rather than replaying
  /// it - and is offered as that.
  final bool hasExtensionApp;
  final VoidCallback? onEdit;

  /// Takes the new name, so only a row with an editor for it offers this. A
  /// Future so the caller can block taps during the network op.
  final Future<void> Function(String)? onRename;
}

// ─── Icon badge ───────────────────────────────────────────────────────────────

class FileIconBadge extends StatefulWidget {
  const FileIconBadge({
    super.key,
    required this.entry,
    this.size = 40,
    this.muted = false,
  });

  final RemoteEntry entry;
  final double size;
  final bool muted;

  @override
  State<FileIconBadge> createState() => _FileIconBadgeState();
}

class _FileIconBadgeState extends State<FileIconBadge> {
  /// Icons already read once, so a badge drawn without a frame to wait for -
  /// the picture under a drag - shows them straight away.
  static final Map<String, Uint8List> _loaded = {};

  String? _fapAppId;
  Uint8List? _fapIcon;

  @override
  void initState() {
    super.initState();
    _resolveFapIcon();
    icon_repo.fapIconRevision.addListener(_onIconRepoChanged);
  }

  @override
  void didUpdateWidget(FileIconBadge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry.name != widget.entry.name) {
      _fapIcon = null;
      _resolveFapIcon();
    }
  }

  @override
  void dispose() {
    icon_repo.fapIconRevision.removeListener(_onIconRepoChanged);
    super.dispose();
  }

  void _onIconRepoChanged() {
    if (mounted) _resolveFapIcon();
  }

  void _resolveFapIcon() {
    final name = widget.entry.name;
    if (widget.entry.isDir || !name.toLowerCase().endsWith('.fap')) {
      _fapAppId = null;
      return;
    }
    final appId = name.substring(0, name.length - 4);
    _fapAppId = appId;
    _fapIcon ??= _loaded[appId];
    icon_repo.readFapIcon(appId).then((bytes) {
      if (bytes == null) return;
      _loaded[appId] = bytes;
      if (mounted && _fapAppId == appId) setState(() => _fapIcon = bytes);
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final visual = fileVisualFor(widget.entry, colors);
    final color = widget.muted ? colors.textMuted : visual.color;
    final badge = QIconBadgeStyle.of(context, color, darkOpacity: 0.14);
    final glyph = widget.size * 0.55;
    final fapIcon = _fapIcon;

    final Widget child;
    if (fapIcon != null) {
      child = QIcon.xbm(
        bytes: fapIcon,
        width: fapIconWidth,
        height: fapIconHeight,
        cacheKey: 'repo:${widget.entry.name}',
        color: badge.foreground,
        size: glyph,
      );
    } else if (visual.asset != null) {
      child = QSvg(
        visual.asset!,
        width: glyph,
        height: glyph,
        color: badge.foreground,
      );
    } else {
      child = Icon(visual.icon, size: glyph, color: badge.foreground);
    }

    return Container(
      width: widget.size,
      height: widget.size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: badge.background,
        borderRadius: BorderRadius.circular(widget.size * 0.28),
      ),
      child: child,
    );
  }
}

/// A small accent check-badge that floats on top of a file icon's corner while
/// the entry is selected. A card-colored ring lifts it off the icon, and the
/// parent stacks use `Clip.none` so it is never clipped by the icon bounds.
class _SelectionCheck extends StatelessWidget {
  const _SelectionCheck();

  static const double _size = 20;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Container(
      width: _size,
      height: _size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: colors.accent,
        border: Border.all(color: colors.card, width: 2),
      ),
      child: Icon(Icons.check, size: _size * 0.6, color: colors.onAccent),
    );
  }
}

class FileGridTile extends StatelessWidget {
  const FileGridTile({
    super.key,
    required this.entry,
    required this.onTap,
    required this.actions,
    this.onLongPress,
    this.selectionMode = false,
    this.selected = false,
    this.selectionActions,
    this.progress,
    this.onCancel,
  });

  final RemoteEntry entry;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final FileEntryActions actions;
  final bool selectionMode;
  final bool selected;

  /// What a right-click offers in place of [actions] while this tile is part
  /// of a selection, and null while it is not.
  final ActionsBuilder? selectionActions;
  final double? progress;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final muted = entry.isHidden || entry.pending;
    final radius = GroupedCardCorners.of(context);

    return Material(
      color: selected ? colors.accent.withValues(alpha: 0.12) : colors.card,
      borderRadius: radius,
      clipBehavior: Clip.antiAlias,
      child: Stack(
        // Expand so the tap target and content fill the whole cell; without
        // this the InkWell/Column shrink-wrap to the name width, making tiles
        // look uneven and leaving most of the cell untappable.
        fit: StackFit.expand,
        children: [
          ProgressFill(progress: progress),
          InkWell(
            onTap: entry.pending ? null : onTap,
            onLongPress: entry.pending ? null : onLongPress,
            onSecondaryTapUp: entry.pending
                ? null
                : (details) => showFileActionsMenu(
                    context,
                    at: details.globalPosition,
                    entry: entry,
                    actions: actions,
                    selectionActions: selectionActions,
                  ),
            borderRadius: radius,
            child: Padding(
              // Fixed top inset + fixed name height → the icon always sits at
              // the same position regardless of how many lines the name takes.
              padding: const EdgeInsets.fromLTRB(6, 12, 6, 8),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.start,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      FileIconBadge(entry: entry, size: 44, muted: muted),
                      if (selectionMode && selected)
                        const Positioned(
                          right: -3,
                          bottom: -3,
                          child: _SelectionCheck(),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 30,
                    child: Text(
                      entry.name,
                      maxLines: 2,
                      textAlign: TextAlign.center,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: muted ? colors.textMuted : colors.textPrimary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        height: 1.2,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (progress != null)
            Positioned(
              top: 6,
              right: 6,
              child: onCancel == null
                  ? SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: colors.accent,
                      ),
                    )
                  : QCancelButton(onCancel: onCancel),
            ),
        ],
      ),
    );
  }
}

// ─── Actions: the sheet, and the menu at the pointer ──────────────────────────

/// Builds a list of actions when a menu is about to show it.
typedef ActionsBuilder = List<ActionItem> Function();

/// What the file manager offers for [entry], in the order both the sheet and
/// the menu show it.
///
/// [onRename] opens the row's own editor. Without one there is no Rename: a
/// grid tile has nowhere to type a name.
List<ActionItem> fileActionItems(
  RemoteEntry entry,
  FileEntryActions actions, {
  VoidCallback? onRename,
}) {
  final items = <ActionItem>[];

  void add(
    IconData icon,
    String label,
    VoidCallback? onTap, {
    bool destructive = false,
  }) {
    if (onTap == null) return;
    items.add(
      ActionItem(
        icon: icon,
        label: label,
        destructive: destructive,
        onTap: onTap,
      ),
    );
  }

  add(Icons.drive_file_rename_outline, l10n.fmRename, onRename);
  add(Icons.copy_outlined, l10n.fmCopy, actions.onCopy);
  add(Icons.drive_file_move_outlined, l10n.fmMove, actions.onCut);
  add(Icons.download_outlined, l10n.fmDownload, actions.onDownload);
  add(Icons.image_outlined, l10n.fmIndexIcon, actions.onIndexIcon);
  add(
    actions.hasExtensionApp ? Icons.open_in_new : Icons.play_arrow,
    actions.hasExtensionApp ? l10n.fileOpenOnFlipper : l10n.fileEmulate,
    actions.onEmulate,
  );
  add(Icons.edit_note, l10n.fileEdit, actions.onEdit);
  if (!entry.isDir) {
    add(
      isShareSupported ? Icons.ios_share : Icons.content_copy,
      isShareSupported ? l10n.shareShare : l10n.fileClipboard,
      actions.onShare,
    );
  }
  add(
    Icons.delete_outline,
    l10n.commonDelete,
    actions.onDelete,
    destructive: true,
  );
  return items;
}

/// Presents [fileActionItems] via the shared [ActionsSheet], so it stays
/// visually and behaviourally identical to the archive category pages.
class FileActionsSheet {
  const FileActionsSheet._();

  static Future<void> show(
    BuildContext context, {
    required RemoteEntry entry,
    required FileEntryActions actions,
    VoidCallback? onRename,
  }) {
    final subtitle = entry.isDir
        ? l10n.typeFolder
        : '${fileTypeLabel(entry)} · ${formatBytes(entry.size)}';

    return ActionsSheet.show(
      context,
      leading: FileIconBadge(entry: entry, size: 40),
      title: entry.name,
      subtitle: subtitle,
      actions: fileActionItems(entry, actions, onRename: onRename),
    );
  }
}

/// The menu a right-click on a row or a tile opens at the pointer: on the
/// selection when the row is part of one ([selectionActions]), and otherwise on
/// [entry] alone.
void showFileActionsMenu(
  BuildContext context, {
  required Offset at,
  required RemoteEntry entry,
  required FileEntryActions actions,
  ActionsBuilder? selectionActions,
  VoidCallback? onRename,
}) => unawaited(
  guarded(
    '[FileManager] open the row menu',
    () => showActionsMenu(
      context,
      at: at,
      actions:
          selectionActions?.call() ??
          fileActionItems(entry, actions, onRename: onRename),
    ),
  ),
);
