import 'package:flutter/material.dart';

import '../../../../services/localization/l10n.dart';
import '../../../../theme/theme.dart';
import '../../data/catalog_api.dart';
import 'menu_style.dart';

/// What the list is ordered by. The labels name the field only - "Update
/// date", never "Recently updated" - so no field ever contradicts the order
/// picked next to it. Only the dates have a second direction.
enum _SortField {
  popularWeek(Icons.local_fire_department_outlined),
  popular(Icons.download_outlined),
  updated(Icons.update_rounded),
  released(Icons.event_outlined),
  name(Icons.sort_by_alpha_rounded);

  const _SortField(this.icon);
  final IconData icon;

  static _SortField of(AppsSort sort) => switch (sort) {
    AppsSort.popularWeek => popularWeek,
    AppsSort.popular => popular,
    AppsSort.newUpdates || AppsSort.oldUpdates => updated,
    AppsSort.newReleases || AppsSort.oldReleases => released,
    AppsSort.alphabetical => name,
  };

  bool get dated => this == updated || this == released;

  /// Whether the server can order by it at all: by one direction of it,
  /// at least.
  bool availableIn(Set<AppsSort> allowed) =>
      allowed.contains(sort(oldestFirst: false)) ||
      allowed.contains(sort(oldestFirst: true));

  AppsSort sort({required bool oldestFirst}) => switch (this) {
    popularWeek => AppsSort.popularWeek,
    popular => AppsSort.popular,
    updated => oldestFirst ? AppsSort.oldUpdates : AppsSort.newUpdates,
    released => oldestFirst ? AppsSort.oldReleases : AppsSort.newReleases,
    name => AppsSort.alphabetical,
  };

  String label(L10n s) => switch (this) {
    popularWeek => s.sortPopularWeek,
    popular => s.sortPopular,
    updated => s.sortFieldUpdated,
    released => s.sortFieldReleased,
    name => s.sortFieldName,
  };
}

/// The order every catalog list opens with.
const AppsSort kDefaultCatalogSort = AppsSort.newUpdates;

bool _oldestFirst(AppsSort sort) =>
    sort == AppsSort.oldUpdates || sort == AppsSort.oldReleases;

/// The order as the button shows it, for its tooltip and screen readers:
/// the field, and for a date the end that comes first - "Update date,
/// Newest first", "Name".
String sortLabel(L10n s, AppsSort sort) {
  final field = _SortField.of(sort);
  if (!field.dated) return field.label(s);
  final direction = _oldestFirst(sort)
      ? s.catalogSortOldestFirst
      : s.sortNewestFirst;
  return '${field.label(s)}, $direction';
}

/// M3 menu dividers: 1dp of outline-variant with 8dp above and below. The
/// theme's own outline variant is unset and falls back to the foreground
/// colour, so it is always given here.
Widget _divider(BuildContext context) =>
    Divider(height: 16, thickness: 1, color: context.appColors.divider);

/// The catalog's sort control. It reads as a filter, not as an action: an
/// outlined 32dp chip naming the current order. The choice opens in a menu
/// under the button, on every window, the same as the catalog's overflow
/// menu. It is two decisions - the field, then, for a date, which end comes
/// first.
class CatalogSortButton extends StatefulWidget {
  const CatalogSortButton({
    super.key,
    required this.value,
    required this.onChanged,
    required this.allowed,
    this.compact = false,
  });

  final AppsSort value;
  final ValueChanged<AppsSort> onChanged;

  /// An icon button only, for headers with no room for the label.
  final bool compact;

  /// The orders the catalog sorts by ([AppsCatalogApi.sorts]); a field is
  /// offered when one of its orders is here.
  final Set<AppsSort> allowed;

  @override
  State<CatalogSortButton> createState() => _CatalogSortButtonState();
}

class _CatalogSortButtonState extends State<CatalogSortButton> {
  final MenuController _menu = MenuController();

  List<_SortField> get _fields => [
    for (final f in _SortField.values)
      if (f.availableIn(widget.allowed)) f,
  ];

  void _open() => _menu.isOpen ? _menu.close() : _menu.open();

  Widget _check(bool on) => on
      ? Icon(Icons.check_rounded, size: 20, color: context.appColors.accent)
      : const SizedBox(width: 20);

  Widget _item({
    required IconData icon,
    required String label,
    required bool selected,
    required bool closeOnActivate,
    required VoidCallback onPressed,
  }) {
    final colors = context.appColors;
    return MenuItemButton(
      closeOnActivate: closeOnActivate,
      leadingIcon: Icon(
        icon,
        size: 20,
        color: selected ? colors.accent : colors.textSecondary,
      ),
      trailingIcon: _check(selected),
      onPressed: onPressed,
      child: Text(
        label,
        style: TextStyle(
          color: selected ? colors.accent : colors.textPrimary,
          fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final s = context.l10n;
    final current = _SortField.of(widget.value);
    final oldestFirst = _oldestFirst(widget.value);
    return MenuAnchor(
      controller: _menu,
      alignmentOffset: const Offset(0, 4),
      style: catalogMenuStyle(context),
      menuChildren: [
        for (final field in _fields)
          _item(
            icon: field.icon,
            label: field.label(s),
            selected: field == current,
            // Picking a date keeps the menu open: its order shows up below.
            closeOnActivate: !field.dated,
            onPressed: () =>
                widget.onChanged(field.sort(oldestFirst: oldestFirst)),
          ),
        if (current.dated) ...[
          _divider(context),
          _item(
            icon: Icons.arrow_downward_rounded,
            label: s.sortNewestFirst,
            selected: !oldestFirst,
            closeOnActivate: true,
            onPressed: () => widget.onChanged(current.sort(oldestFirst: false)),
          ),
          _item(
            icon: Icons.arrow_upward_rounded,
            label: s.catalogSortOldestFirst,
            selected: oldestFirst,
            closeOnActivate: true,
            onPressed: () => widget.onChanged(current.sort(oldestFirst: true)),
          ),
        ],
      ],
      child: widget.compact
          ? IconButton(
              tooltip: '${s.catalogSortTitle}: ${sortLabel(s, widget.value)}',
              // A dot once the order is not the one the catalog opens with,
              // so a changed order is never invisible behind an icon.
              icon: Badge(
                isLabelVisible: widget.value != kDefaultCatalogSort,
                smallSize: 6,
                backgroundColor: colors.accent,
                child: Icon(Icons.sort_rounded, color: colors.textPrimary),
              ),
              onPressed: _open,
            )
          : _SortChip(
              label: current.label(s),
              icon: switch ((current.dated, oldestFirst)) {
                (false, _) => Icons.swap_vert_rounded,
                (true, true) => Icons.arrow_upward_rounded,
                (true, false) => Icons.arrow_downward_rounded,
              },
              semanticsLabel:
                  '${s.catalogSortTitle}: ${sortLabel(s, widget.value)}',
              onTap: _open,
            ),
    );
  }
}

/// An M3 action chip (32dp, 8dp corners, outline) with a trailing dropdown
/// arrow: the "chip that opens a menu" Play and Gmail use for sort.
class _SortChip extends StatelessWidget {
  const _SortChip({
    required this.label,
    required this.icon,
    required this.semanticsLabel,
    required this.onTap,
  });

  /// The field reads in the label; the direction of a date in this icon.
  final String label;
  final IconData icon;
  final String semanticsLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Semantics(
      button: true,
      label: semanticsLabel,
      excludeSemantics: true,
      child: ActionChip(
        onPressed: onTap,
        // The chip is drawn 32dp tall; the hit area keeps the 48dp minimum.
        materialTapTargetSize: MaterialTapTargetSize.padded,
        visualDensity: VisualDensity.standard,
        backgroundColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        side: BorderSide(color: colors.divider),
        // 8dp to the icon, 8dp on to the label, 4dp after the arrow, each
        // less the 1dp outline the chip draws inside its padding. The chip
        // keeps M3's 32dp of content inside that outline.
        padding: const EdgeInsets.fromLTRB(7, 0, 3, 0),
        labelPadding: const EdgeInsets.only(left: 8),
        avatarBoxConstraints: const BoxConstraints.tightFor(
          width: 18,
          height: 18,
        ),
        avatar: Icon(icon, size: 18, color: colors.accent),
        label: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w500,
                color: colors.textPrimary,
              ),
            ),
            const SizedBox(width: 4),
            Icon(
              Icons.arrow_drop_down_rounded,
              size: 20,
              color: colors.textSecondary,
            ),
          ],
        ),
      ),
    );
  }
}
