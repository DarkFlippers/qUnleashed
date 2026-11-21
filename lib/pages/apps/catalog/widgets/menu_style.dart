import 'package:flutter/material.dart';

import '../../../../theme/theme.dart';

/// The surface every catalog menu opens on - the sort menu and the overflow
/// menu alike: the card colour, 8dp above and below the items, 12dp corners.
MenuStyle catalogMenuStyle(BuildContext context) => MenuStyle(
  backgroundColor: WidgetStatePropertyAll(context.appColors.card),
  padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(vertical: 8)),
  shape: WidgetStatePropertyAll(
    RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
  ),
);
