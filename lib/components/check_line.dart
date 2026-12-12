import 'package:flutter/material.dart';

import '../theme/theme.dart';

/// Where a [CheckLine] stands.
enum CheckState {
  /// Under way: a spinner.
  busy,

  /// Done: a check.
  done,

  /// Ended short of done, by the user or by what it waited on.
  stopped,

  /// Came out against what was hoped: a cross.
  failed,
}

/// One line of a run's progress, its glyph saying where it stands, so that a
/// list of them reads as what is done and what is still under way.
class CheckLine extends StatelessWidget {
  const CheckLine(this.text, {super.key, required this.state});

  final String text;
  final CheckState state;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 12,
      children: [
        SizedBox.square(
          dimension: 20,
          child: switch (state) {
            CheckState.busy => const Padding(
              padding: EdgeInsets.all(2),
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            CheckState.done => Icon(
              Icons.check_circle,
              size: 20,
              color: colors.success,
            ),
            CheckState.stopped => Icon(
              Icons.pause_circle,
              size: 20,
              color: colors.textMuted,
            ),
            CheckState.failed => Icon(
              Icons.cancel,
              size: 20,
              color: colors.danger,
            ),
          },
        ),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 15,
              height: 1.35,
              color: state == CheckState.busy
                  ? colors.textPrimary
                  : colors.textSecondary,
            ),
          ),
        ),
      ],
    );
  }
}
