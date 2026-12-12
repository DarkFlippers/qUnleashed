import 'package:flutter/material.dart';

import '../theme/theme.dart';

/// A surface that reports on something beside the controls that act on it:
/// a card being emulated, a device's state.
///
/// [status] is what that something is doing now, with a light that blinks
/// while it runs.
class InfoPanel extends StatelessWidget {
  const InfoPanel({
    super.key,
    this.caption,
    this.status,
    required this.children,
  });

  /// Left out where the parts' own titles say what the panel holds; [status]
  /// then sits beside the first part.
  final String? caption;
  final InfoPanelStatus? status;

  /// The panel's parts, top to bottom; [InfoPanel.divider] between them.
  final List<Widget> children;

  /// A hairline between a panel's parts.
  static Widget divider(BuildContext context) =>
      Divider(height: 1, thickness: 1, color: context.appColors.divider);

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    Widget beside(Widget start) => Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Expanded(child: start),
        if (status case final status?)
          StatusLight(
            status.text,
            color: status.live ? colors.success : colors.textMuted,
            textColor: status.live ? colors.textPrimary : colors.textSecondary,
            blinking: status.live,
          ),
      ],
    );
    return Container(
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
      decoration: BoxDecoration(
        color: colors.card,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 18,
        children: switch (caption) {
          final caption? => [
            beside(
              Text(
                caption,
                style: TextStyle(color: colors.textSecondary, fontSize: 13),
              ),
            ),
            ...children,
          ],
          null => [
            if (children.isNotEmpty) beside(children.first),
            ...children.skip(1),
          ],
        },
      ),
    );
  }
}

/// What an [InfoPanel]'s subject is doing, beside its caption or first part.
class InfoPanelStatus {
  const InfoPanelStatus(this.text, {required this.live});

  final String text;

  /// Running: its light is lit, and blinks.
  final bool live;
}

/// A dot and a word for how something stands, the dot blinking while
/// [blinking], where motion is welcome.
class StatusLight extends StatefulWidget {
  const StatusLight(
    this.text, {
    super.key,
    required this.color,
    required this.textColor,
    this.blinking = false,
  });

  final String text;

  /// The dot's.
  final Color color;
  final Color textColor;
  final bool blinking;

  @override
  State<StatusLight> createState() => _StatusLightState();
}

class _StatusLightState extends State<StatusLight>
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
  void didUpdateWidget(StatusLight old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    if (widget.blinking && !MediaQuery.disableAnimationsOf(context)) {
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
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: [
        FadeTransition(
          opacity: Tween<double>(begin: 1, end: 0.25).animate(_blink),
          child: Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: widget.color,
              shape: BoxShape.circle,
            ),
          ),
        ),
        Text(
          widget.text,
          style: TextStyle(color: widget.textColor, fontSize: 13),
        ),
      ],
    );
  }
}

/// Labels and what they hold, a row each, the labels in one column.
class FactTable extends StatelessWidget {
  const FactTable(this.rows, {super.key});

  final List<(String label, Widget value)> rows;

  @override
  Widget build(BuildContext context) {
    final label = TextStyle(
      color: context.appColors.textSecondary,
      fontSize: 13,
    );
    return Table(
      columnWidths: const {0: IntrinsicColumnWidth()},
      defaultVerticalAlignment: TableCellVerticalAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        for (final (i, (name, value)) in rows.indexed)
          TableRow(
            children: [
              Padding(
                padding: EdgeInsets.only(
                  right: 24,
                  bottom: i == rows.length - 1 ? 0 : 10,
                ),
                child: Text(name, style: label),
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
}
