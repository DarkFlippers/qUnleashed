import 'package:flutter/material.dart';

import '../icon.dart';
import '../../theme/theme.dart';
import '../archive/category.dart';
import '../archive/models/key.dart';
import '../sensitive_surface.dart';
import 'progress_fill.dart';
import 'columns.dart';

const double kSelectionIndicatorWidth = 26;

class ArchiveColumnHeader extends StatelessWidget {
  const ArchiveColumnHeader({
    super.key,
    required this.cols,
    required this.sortKey,
    required this.sortAsc,
    required this.onSort,
    required this.colors,
    this.selectionMode = false,
  });

  final List<SizedColumn> cols;
  final String sortKey;
  final bool sortAsc;
  final ValueChanged<String> onSort;
  final QAppColors colors;
  final bool selectionMode;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: kHeaderHeight,
      color: colors.card.withValues(alpha: 0.7),
      child: Row(
        children: [
          const SizedBox(width: 8),
          if (selectionMode) const SizedBox(width: kSelectionIndicatorWidth),
          for (final e in cols)
            _HeaderCell(
              col: e.col,
              width: e.width,
              active: sortKey == e.col.sortKey,
              asc: sortAsc,
              onSort: e.col.sortKey != null
                  ? () => onSort(e.col.sortKey!)
                  : null,
              colors: colors,
            ),
          const SizedBox(width: 8),
        ],
      ),
    );
  }
}

class _HeaderCell extends StatelessWidget {
  const _HeaderCell({
    required this.col,
    required this.width,
    required this.active,
    required this.asc,
    required this.onSort,
    required this.colors,
  });

  final ArchiveCol col;
  final double width;
  final bool active;
  final bool asc;
  final VoidCallback? onSort;
  final QAppColors colors;

  @override
  Widget build(BuildContext context) {
    final textStyle = TextStyle(
      color: active ? colors.textSecondary : colors.textMuted,
      fontSize: 10,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.6,
    );

    Widget cell = Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: col.right
          ? MainAxisAlignment.end
          : MainAxisAlignment.start,
      children: [
        // Shrinks rather than overflows. A label is a translated string and a
        // column width is a number somebody picked, so the two cannot be kept
        // in step by hand: `appsTableColumns` gave the version column 74 while
        // "VERSION" renders at 74.2, which overflowed the row by 8.2 pixels at
        // every window width - striped in debug, silently clipped in release,
        // and rendered by no test until one was written. The archive's own
        // columns escaped it only because `_requiredWidth` sizes them from the
        // label.
        Flexible(
          child: Text(
            col.label.toUpperCase(),
            style: textStyle,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (active) ...[
          const SizedBox(width: 2),
          Icon(
            asc ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
            size: 10,
            color: colors.textSecondary,
          ),
        ],
      ],
    );

    if (onSort != null) {
      cell = GestureDetector(onTap: onSort, child: cell);
    }

    return SizedBox(
      width: width,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Align(
          alignment: col.right ? Alignment.centerRight : Alignment.centerLeft,
          child: cell,
        ),
      ),
    );
  }
}

class ArchiveTableRow extends StatelessWidget {
  const ArchiveTableRow({
    super.key,
    required this.flipperKey,
    required this.cols,
    required this.colors,
    required this.cat,
    required this.onTap,
    this.onLongPress,
    this.selectionMode = false,
    this.selected = false,
    this.progress,
    this.showCategoryIcon = false,
  });

  final ArchiveKey flipperKey;
  final List<SizedColumn> cols;
  final QAppColors colors;
  final ArchiveCategory cat;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool selectionMode;
  final bool selected;
  final double? progress;

  /// Prefixes the name cell with the key's category icon. Used by the unified
  /// deleted table, where rows mix categories; off for single-category pages.
  final bool showCategoryIcon;

  @override
  Widget build(BuildContext context) {
    final k = flipperKey;
    return Material(
      color: selected ? cat.color.withValues(alpha: 0.12) : colors.card,
      child: Stack(
        children: [
          ProgressFill(progress: progress),
          InkWell(
            onTap: onTap,
            onLongPress: onLongPress,
            splashColor: cat.color.withValues(alpha: 0.06),
            highlightColor: cat.color.withValues(alpha: 0.04),
            child: Container(
              height: kRowHeight,
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: colors.divider.withValues(alpha: 0.6),
                  ),
                ),
              ),
              child: Row(
                children: [
                  const SizedBox(width: 8),
                  if (selectionMode) _selectionIndicator(),
                  for (final e in cols)
                    SizedBox(
                      width: e.width,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: _cellContent(e.col, k),
                      ),
                    ),
                  const SizedBox(width: 8),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _selectionIndicator() {
    return SizedBox(
      width: kSelectionIndicatorWidth,
      child: Icon(
        selected
            ? Icons.check_circle_rounded
            : Icons.radio_button_unchecked_rounded,
        size: 20,
        color: selected ? cat.color : colors.textMuted,
      ),
    );
  }

  Widget _cellContent(ArchiveCol col, ArchiveKey k) {
    if (col.width == 0) return _nameCell(k);
    if (col.sortKey == 'protocol') return _protocolCell(k);
    final text = columnValue(col, k);
    final mono =
        col.sortKey == 'uid' ||
        col.sortKey == 'data' ||
        col.sortKey == 'frequency';
    if (mono) return _monoCell(text, right: col.right);
    final muted = col.sortKey == 'size' || col.sortKey == 'mtime';
    return _textCell(text, right: col.right, muted: muted);
  }

  Widget _protocolCell(ArchiveKey k) {
    final proto = k.protocol;
    if (proto == null) return _textCell('—');
    final hasRaw = k.meta?['has_raw'] == '1';
    return Row(
      children: [
        Flexible(
          child: Text(
            proto,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: colors.textSecondary, fontSize: 12),
          ),
        ),
        if (hasRaw && proto != 'RAW') ...[
          const SizedBox(width: 4),
          Text(
            '(raw)',
            style: TextStyle(color: colors.textMuted, fontSize: 10),
          ),
        ],
      ],
    );
  }

  Widget _nameCell(ArchiveKey k) {
    final sub = k.subFolder.isEmpty ? '' : '${k.subFolder}/';
    final relDir = k.category.flipperDirs.length > 1
        ? '/${k.flipperDir}/$sub'
        : '/$sub';
    final labels = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        SensitiveText(
          k.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: colors.textPrimary,
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
        ),
        Text(
          relDir,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: colors.textMuted, fontSize: 10),
        ),
      ],
    );
    if (!showCategoryIcon) return labels;
    return Row(
      children: [
        QIconBadge(
          asset: k.asset,
          color: k.category.color,
          size: 28,
          iconSize: 16,
          backgroundOpacity: 0.14,
          borderRadius: 7,
        ),
        const SizedBox(width: 8),
        Expanded(child: labels),
      ],
    );
  }

  Widget _textCell(String text, {bool right = false, bool muted = false}) {
    return Align(
      alignment: right ? Alignment.centerRight : Alignment.centerLeft,
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: muted ? colors.textMuted : colors.textSecondary,
          fontSize: 12,
        ),
      ),
    );
  }

  Widget _monoCell(String text, {bool right = false}) {
    return Align(
      alignment: right ? Alignment.centerRight : Alignment.centerLeft,
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: colors.textSecondary,
          fontSize: 11,
          fontFamily: 'monospace',
          letterSpacing: 0.3,
        ),
      ),
    );
  }
}
