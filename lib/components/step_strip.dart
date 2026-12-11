import 'package:flutter/material.dart';

import '../theme/theme.dart';

/// A flow's steps in a row: those behind with a check and what they settled,
/// the current one numbered in the accent, those ahead numbered in outline.
///
/// Where the labels do not fit, the steps become a track of badges with only
/// the current one named under it; the others are named on hover or a long
/// press.
class StepStrip extends StatelessWidget {
  const StepStrip({
    super.key,
    required this.labels,
    required this.current,
    this.currentDone = false,
  });

  /// Each step's label, in order. A step behind says what it settled: "Card
  /// 04A1B2C3" tells more than "Card".
  final List<String> labels;

  /// The index of the step under way.
  final int current;

  /// The current step is finished too, and the next waits to be begun.
  final bool currentDone;

  static const _badge = 26.0;
  static const _gap = 8.0;
  static const _connector = 40.0;

  TextStyle _labelStyle(BuildContext context, int step) {
    final colors = context.appColors;
    return TextStyle(
      fontSize: 14,
      color: step == current ? colors.textPrimary : colors.textSecondary,
      fontWeight: step == current ? FontWeight.w700 : FontWeight.w400,
    );
  }

  /// How wide the steps are with their labels, laid in one line.
  double _fullWidth(BuildContext context) {
    final base = DefaultTextStyle.of(context).style;
    var width = (labels.length - 1) * (_connector + 2 * _gap);
    for (var i = 0; i < labels.length; i++) {
      final label = TextPainter(
        text: TextSpan(
          text: labels[i],
          style: base.merge(_labelStyle(context, i)),
        ),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      width += _badge + _gap + label.width;
      label.dispose();
    }
    return width;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final connector = Container(
        height: 2,
        margin: const EdgeInsets.symmetric(horizontal: _gap),
        color: context.appColors.divider,
      );
      if (_fullWidth(context) <= constraints.maxWidth) {
        return Row(
          children: [
            for (var i = 0; i < labels.length; i++) ...[
              if (i > 0)
                SizedBox(width: _connector + 2 * _gap, child: connector),
              Semantics(
                selected: i == current,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _badgeOf(context, i),
                    const SizedBox(width: _gap),
                    Text(labels[i], style: _labelStyle(context, i)),
                  ],
                ),
              ),
            ],
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: _gap,
        children: [
          Row(
            children: [
              for (var i = 0; i < labels.length; i++) ...[
                if (i > 0) Expanded(child: connector),
                Tooltip(
                  message: labels[i],
                  excludeFromSemantics: true,
                  child: Semantics(
                    selected: i == current,
                    label: labels[i],
                    child: ExcludeSemantics(child: _badgeOf(context, i)),
                  ),
                ),
              ],
            ],
          ),
          ExcludeSemantics(
            child: Text(labels[current], style: _labelStyle(context, current)),
          ),
        ],
      );
    },
  );

  Widget _badgeOf(BuildContext context, int step) {
    final colors = context.appColors;
    if (step < current || (step == current && currentDone)) {
      return _Badge(
        fill: colors.divider,
        child: Icon(Icons.check, size: 16, color: colors.success),
      );
    }
    final number = '${step + 1}';
    if (step == current) {
      return _Badge(
        fill: colors.accent,
        child: Text(
          number,
          style: TextStyle(
            color: colors.onAccent,
            fontSize: 13,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
    }
    return _Badge(
      outline: colors.textMuted,
      child: Text(
        number,
        style: TextStyle(color: colors.textSecondary, fontSize: 13),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({this.fill, this.outline, required this.child});

  final Color? fill;
  final Color? outline;
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    width: StepStrip._badge,
    height: StepStrip._badge,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: fill,
      shape: BoxShape.circle,
      border: outline == null ? null : Border.all(color: outline!),
    ),
    child: child,
  );
}
