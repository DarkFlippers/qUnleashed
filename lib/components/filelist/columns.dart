import 'dart:math';

import '../../services/localization/l10n.dart';
import '../format.dart';
import '../archive/category.dart';
import '../archive/models/key.dart';

class ArchiveCol {
  const ArchiveCol(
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

typedef SizedColumn = ({ArchiveCol col, double width});

/// One entry in the toolbar's sort sheet.
typedef SortOption = ({String key, String label});

/// The sort choices the toolbar offers for the table built from [cols].
///
/// Folder leads, and is the one choice with no column behind it: the table
/// prints a file's name and its folder in the same cell, so there is no header
/// to tap for it (#122). The rest follow the columns in table order, which
/// also puts a sort back within reach after [layoutColumns] has dropped the
/// column that offered it - on a 320-wide phone that is Protocols in the
/// infrared table, and everything past the name in the deleted one. A column
/// with no `hideLevel` is never dropped and keeps its header at any width.
///
/// The name column's label is "Name / Folder" - or "Remote / Folder", or
/// "Key / Folder", or "Script / Folder" - which reads as a third thing next
/// to "Name" and "Folder, then name"; the sheet says what the sort does
/// instead of what the column holds.
List<SortOption> sortOptionsFor(List<ArchiveCol> cols) {
  final s = l10n;
  return [
    (key: 'folder', label: s.sortByFolder),
    for (final c in cols)
      if (c.sortKey case final key?)
        (key: key, label: key == 'name' ? s.sortByName : c.label),
  ];
}

const double kNameMinWidth = 140;
const double kRowHeight = 48;
const double kHeaderHeight = 34;

/// Single column set for the unified "Deleted" table, which mixes files from
/// every category. Keeps only fields common to all of them: name/folder (with a
/// per-row category icon), the parsed protocol/type, size and modified time.
List<ArchiveCol> deletedColumns() {
  final s = l10n;
  return [
    ArchiveCol(s.colNameFolder, 0, sortKey: 'name'),
    ArchiveCol(s.colProtocol, 150, sortKey: 'protocol', hideLevel: 3),
    ArchiveCol(s.colSize, 68, sortKey: 'size', right: true, hideLevel: 1),
    ArchiveCol(s.colModified, 88, sortKey: 'mtime', right: true, hideLevel: 2),
  ];
}

List<ArchiveCol> columnsFor(ArchiveCategory cat) {
  final s = l10n;
  switch (cat) {
    case ArchiveCategory.nfc:
      return [
        ArchiveCol(s.colNameFolder, 0, sortKey: 'name'),
        ArchiveCol(s.colType, 140, sortKey: 'type'),
        ArchiveCol('UID', 190, sortKey: 'uid', hideLevel: 2),
        ArchiveCol(s.colSize, 68, sortKey: 'size', right: true, hideLevel: 1),
        ArchiveCol(
          s.colModified,
          88,
          sortKey: 'mtime',
          right: true,
          hideLevel: 3,
        ),
      ];
    case ArchiveCategory.rfid:
      return [
        ArchiveCol(s.colKeyFolder, 0, sortKey: 'name'),
        ArchiveCol(s.colType, 120, sortKey: 'type'),
        ArchiveCol(s.colData, 190, sortKey: 'data', hideLevel: 2),
        ArchiveCol(s.colSize, 68, sortKey: 'size', right: true, hideLevel: 1),
        ArchiveCol(
          s.colModified,
          88,
          sortKey: 'mtime',
          right: true,
          hideLevel: 3,
        ),
      ];
    case ArchiveCategory.infrared:
      return [
        ArchiveCol(s.colRemoteFolder, 0, sortKey: 'name'),
        ArchiveCol(s.colSignals, 72, sortKey: 'signals', right: true),
        ArchiveCol(s.colProtocols, 170, sortKey: 'protocols', hideLevel: 2),
        ArchiveCol(
          s.colModified,
          88,
          sortKey: 'mtime',
          right: true,
          hideLevel: 3,
        ),
      ];
    case ArchiveCategory.subghz:
    case ArchiveCategory.wardriving:
      return [
        ArchiveCol(s.colNameFolder, 0, sortKey: 'name'),
        ArchiveCol(s.colFrequency, 104, sortKey: 'frequency', right: true),
        ArchiveCol(s.colProtocol, 120, sortKey: 'protocol'),
        ArchiveCol(s.colPreset, 100, hideLevel: 2),
        ArchiveCol(s.colModulation, 56, sortKey: 'modulation', hideLevel: 1),
        ArchiveCol(
          s.colModified,
          88,
          sortKey: 'mtime',
          right: true,
          hideLevel: 3,
        ),
      ];
    case ArchiveCategory.ibutton:
      return [
        ArchiveCol(s.colKeyFolder, 0, sortKey: 'name'),
        ArchiveCol(s.colType, 120, sortKey: 'type'),
        ArchiveCol(s.colSize, 68, sortKey: 'size', right: true, hideLevel: 1),
        ArchiveCol(
          s.colModified,
          88,
          sortKey: 'mtime',
          right: true,
          hideLevel: 3,
        ),
      ];
    case ArchiveCategory.badusb:
      return [
        ArchiveCol(s.colScriptFolder, 0, sortKey: 'name'),
        ArchiveCol(s.colKind, 76, sortKey: 'kind'),
        ArchiveCol(s.colLines, 60, sortKey: 'lines', right: true, hideLevel: 2),
        ArchiveCol(s.colSize, 68, sortKey: 'size', right: true, hideLevel: 1),
        ArchiveCol(
          s.colModified,
          88,
          sortKey: 'mtime',
          right: true,
          hideLevel: 3,
        ),
      ];
    case ArchiveCategory.javascript:
      return [
        ArchiveCol(s.colScriptFolder, 0, sortKey: 'name'),
        ArchiveCol(s.colSize, 68, sortKey: 'size', right: true, hideLevel: 1),
        ArchiveCol(
          s.colModified,
          88,
          sortKey: 'mtime',
          right: true,
          hideLevel: 3,
        ),
      ];
  }
}

String columnValue(ArchiveCol col, ArchiveKey k) {
  switch (col.sortKey) {
    case 'type':
      return k.protocol ?? '—';
    case 'uid':
      return k.meta?['uid'] ?? '—';
    case 'data':
      return k.meta?['data'] ?? '—';
    case 'signals':
      return k.meta?['signals'] ?? '—';
    case 'protocols':
      return k.meta?['protocols'] ?? '—';
    case 'frequency':
      final hz = int.tryParse(k.meta?['frequency'] ?? '');
      return hz != null
          ? '${(hz / 1000000).toStringAsFixed(3)} MHz'
          : (k.extra ?? '—');
    case 'protocol':
      final proto = k.protocol;
      if (proto == null) return '—';
      final hasRaw = k.meta?['has_raw'] == '1';
      return hasRaw && proto != 'RAW' ? '$proto (raw)' : proto;
    case 'modulation':
      return k.meta?['modulation'] ?? '—';
    case 'kind':
      return k.meta?['kind'] ?? '—';
    case 'lines':
      return k.meta?['lines'] ?? '—';
    case 'size':
      return formatBytes(k.localSize, space: false, gigabytes: false);
    case 'mtime':
      return fmtMtime(k.mtime);
    default:
      return '';
  }
}

/// The room a column needs for [label]: its capitals, a cell's padding and the
/// sort arrow, with some to spare.
///
/// A column is never narrower, whatever it would take at most for its content.
/// A cap picked for the English cut the last letter off the Croatian
/// "Izmijenjeno" and the Russian "Сигналы". #740.
double headerLabelWidth(String label) => 28 + textWidth(l10n.capitals(label));

/// About what [text] takes in a table, at the size a table has.
double textWidth(String text) =>
    text.runes.fold(0, (width, letter) => width + _letterWidth(letter));

/// Korean and Chinese characters fill a square of the font size, and a capital
/// of any other language takes about two thirds of it, a Cyrillic one more.
double _letterWidth(int letter) => letter >= 0x2E80 ? 10.6 : 7.2;

double _requiredWidth(ArchiveCol col, List<ArchiveKey> keys) {
  final mono = col.sortKey == 'uid' || col.sortKey == 'data';
  final charW = mono ? 6.9 : 7.2;
  var contentW = 0.0;
  for (final k in keys) {
    final w = (columnValue(col, k).length + 1) * charW;
    if (w > contentW) contentW = w;
  }
  return max(headerLabelWidth(col.label), min(contentW + 8, col.width));
}

List<SizedColumn> visibleColumns(
  ArchiveCategory cat,
  double availableWidth,
  List<ArchiveKey> keys,
) => layoutColumns(columnsFor(cat), availableWidth, keys);

/// Resolves the visible subset of [all] and their widths for [availableWidth],
/// progressively hiding higher [ArchiveCol.hideLevel] columns until the name
/// column fits. Shared by the per-category and unified deleted tables.
List<SizedColumn> layoutColumns(
  List<ArchiveCol> all,
  double availableWidth,
  List<ArchiveKey> keys,
) {
  final req = <ArchiveCol, double>{
    for (final c in all)
      if (c.width > 0) c: _requiredWidth(c, keys),
  };

  List<SizedColumn> sized(List<ArchiveCol> visible, double nameW) => [
    for (final c in visible) (col: c, width: c.width == 0 ? nameW : req[c]!),
  ];

  for (var level = 0; level <= 3; level++) {
    final visible = all
        .where((c) => c.hideLevel == null || c.hideLevel! > level)
        .toList();
    final fixed = visible
        .where((c) => c.width > 0)
        .fold(0.0, (s, c) => s + req[c]!);
    final nameW = availableWidth - fixed - 16;
    if (nameW >= kNameMinWidth) return sized(visible, nameW);
  }

  final core = all.where((c) => c.hideLevel == null).toList();
  final fixed = core.where((c) => c.width > 0).fold(0.0, (s, c) => s + req[c]!);
  // Nothing left to hide, so the name column takes what remains rather than
  // its minimum: clamping it up to kNameMinWidth here made the header wider
  // than the row it sits in, and the column that got clipped was the last one
  // rather than this one. At 320 - the narrowest width the project declares -
  // subghz and wardriving overflowed by 4.2 pixels, which is 140 against the
  // 136 that was actually free. The floor at zero is for arithmetic rather
  // than for layout; progressive hiding above has already given up by here.
  final nameW = (availableWidth - fixed - 16).clamp(0.0, double.infinity);
  return sized(core, nameW);
}
