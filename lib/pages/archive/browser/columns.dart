import 'dart:math';

import 'package:flutter/material.dart';

import '../../../services/localization/l10n.dart';
import '../../../components/filelist/columns.dart'
    show headerLabelWidth, textWidth;
import '../../../components/format.dart';
import '../../../theme/theme.dart';
import 'controller.dart';
import 'widgets/file_type.dart';

class FileCol {
  const FileCol(
    this.label,
    this.width, {
    this.sortKey,
    this.right = false,
    this.hideLevel,
  });

  final String label;
  final double width;
  final String? sortKey;
  final bool right;
  final int? hideLevel;
}

/// A column and the width it is given: null takes what the others leave.
typedef SizedFileCol = ({FileCol col, double? width});

Color fileBarColor(QAppColors colors) => colors.card.withValues(alpha: 0.7);

const double kFileNameMinWidth = 130;
const double kFileRowHeight = 48;
const double kFileHeaderHeight = 34;
const double kFileSelectionWidth = 26;
const double kFileTrailingWidth = 36;

List<FileCol> fileColumns() {
  final s = l10n;
  return [
    FileCol(s.colNameFolder, 0, sortKey: 'name'),
    FileCol(s.colType, 130, sortKey: 'type'),
    FileCol(s.colSize, 76, sortKey: 'size', right: true, hideLevel: 1),
  ];
}

String fileColumnValue(FileCol col, RemoteEntry e) {
  switch (col.sortKey) {
    case 'type':
      return fileTypeLabel(e);
    case 'size':
      return e.isDir
          ? '—'
          : formatBytes(e.size, space: false, gigabytes: false);
    default:
      return '';
  }
}

double _requiredWidth(FileCol col, List<RemoteEntry> entries) {
  var contentW = 0.0;
  for (final e in entries) {
    final w = textWidth(fileColumnValue(col, e)) + 7.2;
    if (w > contentW) contentW = w;
  }
  return max(headerLabelWidth(col.label), min(contentW + 8, col.width));
}

List<SizedFileCol> layoutFileColumns(
  List<FileCol> all,
  double availableWidth,
  List<RemoteEntry> entries,
) {
  final sized = <SizedFileCol>[
    for (final c in all)
      (col: c, width: c.width > 0 ? _requiredWidth(c, entries) : null),
  ];
  for (var level = 0; level <= 3; level++) {
    final visible = sized
        .where((c) => c.col.hideLevel == null || c.col.hideLevel! > level)
        .toList();
    final fixed = visible.fold(0.0, (sum, c) => sum + (c.width ?? 0));
    if (availableWidth - fixed - 16 >= kFileNameMinWidth) return visible;
  }
  return sized.where((c) => c.col.hideLevel == null).toList();
}
