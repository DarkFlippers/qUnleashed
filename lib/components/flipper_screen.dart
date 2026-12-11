import 'package:flutter/material.dart';

import '../theme/theme.dart';
import 'pixel_font.dart';

/// What the Flipper is or does, set as its own screen sets text: the pixel
/// face in the screen's colours, inside a captioned panel.
///
/// For a view of the device's state rather than a form - the card an
/// emulation answers as, what a reader did to it - so that it reads as the
/// Flipper's, apart from the app's controls beside it.
class FlipperScreenPanel extends StatelessWidget {
  const FlipperScreenPanel({
    super.key,
    required this.caption,
    this.status,
    required this.children,
  });

  final String caption;

  /// Beside the caption: what the Flipper is doing, lit while it runs.
  final FlipperScreenStatus? status;

  /// The screen's lines, set in [flipperScreenText].
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: colors.card,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  caption,
                  style: TextStyle(color: colors.textSecondary, fontSize: 13),
                ),
              ),
              if (status case final status?) _StatusLight(status),
            ],
          ),
          const SizedBox(height: 12),
          DecoratedBox(
            decoration: BoxDecoration(
              color: colors.screenBackground,
              border: Border.all(color: colors.screenBorder, width: 6),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 20),
              child: DefaultTextStyle(
                style: flipperScreenText(context),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 14,
                  children: children,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// [FlipperScreenPanel]'s text at [size]: the screen's ink, which is its
/// border's colour.
TextStyle flipperScreenText(BuildContext context, {double size = 22}) =>
    TextStyle(
      fontFamily: kPixelFontFamily,
      fontFamilyFallback: kPixelFontFallback,
      fontSize: size,
      height: 1.15,
      color: context.appColors.screenBorder,
    );

/// What the Flipper is doing, beside a [FlipperScreenPanel]'s caption.
class FlipperScreenStatus {
  const FlipperScreenStatus(this.text, {required this.live});

  final String text;

  /// Running: its light blinks.
  final bool live;
}

class _StatusLight extends StatefulWidget {
  const _StatusLight(this.status);

  final FlipperScreenStatus status;

  @override
  State<_StatusLight> createState() => _StatusLightState();
}

class _StatusLightState extends State<_StatusLight>
    with SingleTickerProviderStateMixin {
  late final _blink = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 600),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(_StatusLight old) {
    super.didUpdateWidget(old);
    _sync();
  }

  /// Blinks only while live and only where motion is welcome.
  void _sync() {
    if (widget.status.live && !MediaQuery.disableAnimationsOf(context)) {
      if (!_blink.isAnimating) _blink.repeat(reverse: true);
    } else {
      _blink.value = 0;
    }
  }

  @override
  void dispose() {
    _blink.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final live = widget.status.live;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        FadeTransition(
          opacity: Tween<double>(begin: 1, end: 0.25).animate(_blink),
          child: Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: live ? colors.success : colors.textMuted,
              shape: BoxShape.circle,
            ),
          ),
        ),
        const SizedBox(width: 6),
        Text(
          widget.status.text,
          style: TextStyle(color: colors.textSecondary, fontSize: 13),
        ),
      ],
    );
  }
}

/// A dashed line across a [FlipperScreenPanel], between its parts.
class ScreenRule extends StatelessWidget {
  const ScreenRule({super.key});

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size.fromHeight(2),
    painter: _DashPainter(context.appColors.screenBorder),
  );
}

class _DashPainter extends CustomPainter {
  const _DashPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = size.height;
    final y = size.height / 2;
    for (var x = 0.0; x < size.width; x += 10) {
      canvas.drawLine(Offset(x, y), Offset(x + 6, y), paint);
    }
  }

  @override
  bool shouldRepaint(_DashPainter old) => old.color != color;
}

/// Labels and what they hold, a row each, the labels in one column.
class ScreenFacts extends StatelessWidget {
  const ScreenFacts(this.rows, {super.key});

  final List<(String label, Widget value)> rows;

  @override
  Widget build(BuildContext context) => Table(
    columnWidths: const {0: IntrinsicColumnWidth()},
    defaultVerticalAlignment: TableCellVerticalAlignment.middle,
    children: [
      for (final (i, (label, value)) in rows.indexed)
        TableRow(
          children: [
            Padding(
              padding: EdgeInsets.only(
                right: 24,
                bottom: i == rows.length - 1 ? 0 : 10,
              ),
              child: Text(label),
            ),
            Padding(
              padding: EdgeInsets.only(bottom: i == rows.length - 1 ? 0 : 10),
              child: value,
            ),
          ],
        ),
    ],
  );
}
