import 'package:flutter/material.dart';

import '../theme/theme.dart';

/// Opens [items] as a menu at the pointer, [at] being where it is on the
/// screen, and answers what was picked.
///
/// As far from either edge as from the other, so that the menu opens from the
/// pointer in the reading direction, as a desktop's does: a popup menu
/// otherwise grows towards the side with more room, as from a button, and a
/// click right of the middle opened it to the left of the pointer.
Future<T?> showPointerMenu<T>(
  BuildContext context, {
  required Offset at,
  required List<PopupMenuEntry<T>> items,
}) {
  final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
  final local = overlay.globalToLocal(at);
  final edge = Directionality.of(context) == TextDirection.rtl
      ? overlay.size.width - local.dx
      : local.dx;
  return showMenu<T>(
    context: context,
    position: RelativeRect.fromLTRB(edge, local.dy, edge, local.dy),
    items: items,
  );
}

/// A menu item's icon and label.
class MenuLine extends StatelessWidget {
  const MenuLine({
    super.key,
    required this.icon,
    required this.label,
    this.destructive = false,
  });

  final IconData icon;
  final String label;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Row(
      children: [
        Icon(
          icon,
          size: 18,
          color: destructive ? colors.danger : colors.textSecondary,
        ),
        const SizedBox(width: 10),
        // A menu has a widest width, and a translated label can pass it.
        Flexible(
          child: Text(
            label,
            style: TextStyle(
              color: destructive ? colors.danger : colors.textPrimary,
              fontSize: 14,
            ),
          ),
        ),
      ],
    );
  }
}
