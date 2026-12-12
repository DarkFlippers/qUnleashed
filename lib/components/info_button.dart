import 'dart:async';

import 'package:flutter/material.dart';

import '../services/guarded.dart';
import '../services/localization/l10n.dart';
import '../theme/theme.dart';

/// An (i) that opens a short explanation of what it stands beside.
class InfoButton extends StatelessWidget {
  const InfoButton({
    super.key,
    required this.tooltip,
    required this.title,
    required this.body,
    this.compact = false,
  });

  final String tooltip;
  final String title;
  final String body;

  /// Sized to sit in a line of text rather than in a toolbar.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return IconButton(
      tooltip: tooltip,
      icon: Icon(Icons.info_outline, size: compact ? 18 : null),
      visualDensity: compact ? VisualDensity.compact : null,
      onPressed: () {
        final colors = context.appColors;
        unawaited(
          guarded(
            '[InfoButton] $tooltip',
            () => showDialog<void>(
              context: context,
              builder: (dialog) => AlertDialog(
                title: Text(title, style: TextStyle(color: colors.dialogText)),
                content: Text(
                  body,
                  style: TextStyle(color: colors.dialogMuted, height: 1.4),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(dialog).pop(),
                    child: Text(l10n.commonGotIt),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
