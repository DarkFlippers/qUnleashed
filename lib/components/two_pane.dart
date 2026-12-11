import 'package:flutter/material.dart';

/// A page of controls beside what they act on: side by side on a wide page,
/// the controls first on a narrow one. [header] runs across both.
///
/// Measured on the page rather than the window, so a page that shares the
/// window with the side bar stacks sooner. Scrolls as a whole: two panes
/// scrolling apart would leave the controls out of step with their subject.
class TwoPane extends StatelessWidget {
  const TwoPane({
    super.key,
    this.header,
    required this.start,
    required this.end,
  });

  /// The page width from which the panes sit side by side.
  static const double wideFrom = 880;

  /// The widest the content grows: past it, lines get too long to read.
  static const double maxWidth = 1040;

  final Widget? header;

  /// The controls.
  final Widget start;

  /// What they act on.
  final Widget end;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final wide = constraints.maxWidth >= wideFrom;
      return SingleChildScrollView(
        padding: wide
            ? const EdgeInsets.fromLTRB(24, 32, 24, 40)
            : const EdgeInsets.all(16),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: maxWidth),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (header case final header?) ...[
                  header,
                  SizedBox(height: wide ? 32 : 20),
                ],
                if (wide)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(flex: 44, child: start),
                      const SizedBox(width: 48),
                      Expanded(flex: 56, child: end),
                    ],
                  )
                else ...[
                  start,
                  const SizedBox(height: 24),
                  end,
                ],
              ],
            ),
          ),
        ),
      );
    },
  );
}
