import 'package:flutter/material.dart';

import '../theme/theme.dart';

/// M3 foundations: at least 48dp of touch target, whatever the painted ball
/// is. The ring and its gap are painted inside the same square, so the ball
/// leaves room for both.
const double _kTouchTarget = 48;
const double _kBallRadius = 13;
const double _kRingStroke = 2.5;
const double _kRingGap = 2;

/// A colour swatch drawn as a ball, chosen from a radio group.
///
/// M3 has no swatch radio, so this is a custom indicator carrying the
/// selection logic of a [Radio]: a group of these reads out like one, with
/// exactly one checked. The visual follows the M3 conventions that exist for
/// it - the ring-with-gap for the chosen state (the only selection mark that
/// reads on every colour combination), a hairline so a light half does not
/// disappear on a light surface, and the 48dp touch target around the
/// smaller painted ball.
///
/// The seam between the halves is tilted 45° - a diagonal through the
/// middle - so it stays direction-neutral under RTL. On a preset ball the
/// halves are brightness over accent, which is the pair of axes a preset
/// draws; on a manual accent ball both halves are the same colour.
class ThemeSwatch extends StatelessWidget {
  const ThemeSwatch({
    super.key,
    required this.top,
    required this.bottom,
    required this.selected,
    required this.onTap,
    required this.semanticLabel,
  });

  /// The upper-left half's colour - the brightness half of a preset.
  final Color top;

  /// The lower-right half's colour - the accent half of a preset.
  final Color bottom;

  final bool selected;

  final VoidCallback onTap;

  /// What a screen reader announces for this ball.
  final String semanticLabel;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: selected,
      button: true,
      label: semanticLabel,
      child: SizedBox.square(
        dimension: _kTouchTarget,
        child: InkResponse(
          onTap: onTap,
          radius: _kTouchTarget / 2,
          child: CustomPaint(
            painter: _SwatchPainter(
              top: top,
              bottom: bottom,
              // The hairline keeps a light half visible on a light card,
              // and the ring takes its colour from the theme rather than
              // from the ball - one ring colour reads on every combination.
              hairline: colors.divider,
              ring: selected ? colors.accent : null,
            ),
          ),
        ),
      ),
    );
  }
}

class _SwatchPainter extends CustomPainter {
  const _SwatchPainter({
    required this.top,
    required this.bottom,
    required this.hairline,
    required this.ring,
  });

  final Color top;
  final Color bottom;
  final Color hairline;
  final Color? ring;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    const ballRadius = _kBallRadius;
    final paint = Paint()
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    // The two halves, split by a seam tilted 45° through the middle of the
    // ball: each half is clipped to one side of that diagonal, so the
    // boundary reads as a tilt rather than a horizontal cut. The overshoot
    // keeps the clip past the antialiased edge of the circle.
    final r = ballRadius + 1;
    paint.color = top;
    canvas.save();
    canvas.clipPath(
      Path()
        ..moveTo(center.dx - r, center.dy - r)
        ..lineTo(center.dx + r, center.dy - r)
        ..lineTo(center.dx - r, center.dy + r)
        ..close(),
    );
    canvas.drawCircle(center, ballRadius, paint);
    canvas.restore();
    paint.color = bottom;
    canvas.save();
    canvas.clipPath(
      Path()
        ..moveTo(center.dx + r, center.dy - r)
        ..lineTo(center.dx + r, center.dy + r)
        ..lineTo(center.dx - r, center.dy + r)
        ..close(),
    );
    canvas.drawCircle(center, ballRadius, paint);
    canvas.restore();

    // The hairline: a 1dp stroke on the circle's edge, so a light half
    // does not vanish into a light card.
    paint
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = hairline;
    canvas.drawCircle(center, ballRadius - 0.5, paint);

    // The chosen ring, with the gap: the M3 radio draws its ring outside
    // the filled mark with the surface between them. Same idea here - the
    // ring sits a gap away from the ball.
    if (ring case final ringColor?) {
      paint
        ..style = PaintingStyle.stroke
        ..strokeWidth = _kRingStroke
        ..color = ringColor;
      canvas.drawCircle(
        center,
        ballRadius + _kRingGap + _kRingStroke / 2,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_SwatchPainter old) =>
      old.top != top ||
      old.bottom != bottom ||
      old.hairline != hairline ||
      old.ring != ring;
}
