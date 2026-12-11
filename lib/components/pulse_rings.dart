import 'package:flutter/material.dart';

import '../theme/theme.dart';

/// Rings spreading from [child], for waiting on something held to the
/// Flipper: a card to read, a reader to answer.
///
/// Still where motion is unwelcome: the rings then sit as one outline.
class PulseRings extends StatefulWidget {
  const PulseRings({
    super.key,
    this.size = 56,
    this.color,
    required this.child,
  });

  final double size;

  /// The accent when null.
  final Color? color;
  final Widget child;

  @override
  State<PulseRings> createState() => _PulseRingsState();
}

class _PulseRingsState extends State<PulseRings>
    with SingleTickerProviderStateMixin {
  late final _spread = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _spread.value = 0.5;
    } else if (!_spread.isAnimating) {
      _spread.repeat();
    }
  }

  @override
  void dispose() {
    _spread.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color ?? context.appColors.accent;
    Widget ring(double phase) => AnimatedBuilder(
      animation: _spread,
      builder: (context, _) {
        final t = (_spread.value + phase) % 1;
        return Transform.scale(
          scale: 0.55 + 0.95 * t,
          child: Opacity(
            opacity: 0.9 * (1 - t),
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: color, width: 2),
              ),
            ),
          ),
        );
      },
    );
    return SizedBox.square(
      dimension: widget.size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(child: ring(0)),
          Positioned.fill(child: ring(0.5)),
          widget.child,
        ],
      ),
    );
  }
}
