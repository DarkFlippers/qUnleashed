import 'package:flutter/material.dart';

import '../../../../components/icon.dart';
import '../../../../services/localization/l10n.dart';
import '../../../../theme/theme.dart';

class DeviceActionsRow extends StatelessWidget {
  const DeviceActionsRow({
    super.key,
    required this.onRemoteControl,
    required this.onPlayAlert,
    required this.onReboot,
  });

  static const double _spacing = 10;
  static const double _iconSize = 26;
  static const double _contentSpacing = 10;
  static const double _minWideButtonWidth = 170;

  final VoidCallback onRemoteControl;
  final VoidCallback? onPlayAlert;
  final VoidCallback onReboot;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return LayoutBuilder(
      builder: (context, constraints) {
        const buttonCount = 3;
        final buttonWidth =
            (constraints.maxWidth - _spacing * (buttonCount - 1)) / buttonCount;
        final horizontal = buttonWidth >= _minWideButtonWidth;
        // A floor, not a height: at a large text size a stacked label needs
        // more than the square, and the button grows to hold it rather than
        // the label overflowing its bottom. `IntrinsicHeight` sizes the row to
        // the tallest button and `stretch` holds all three to it, so a label
        // that wraps in one button does not leave the row ragged. #666.
        final minHeight = horizontal ? 72.0 : buttonWidth;

        Widget button(Widget child) => Expanded(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: minHeight),
            child: child,
          ),
        );

        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              button(
                _DeviceActionButton(
                  iconAsset: 'assets/ic/app/controller.svg',
                  label: context.l10n.deviceActionRemote,
                  iconColor: colors.accent,
                  textColor: colors.textPrimary,
                  horizontal: horizontal,
                  onTap: onRemoteControl,
                ),
              ),
              const SizedBox(width: _spacing),
              button(
                _DeviceActionButton(
                  iconAsset: 'assets/ic/device/ring.svg',
                  label: context.l10n.deviceActionPlayAlert,
                  iconColor: onPlayAlert == null
                      ? colors.textMuted
                      : colors.accent,
                  textColor: onPlayAlert == null
                      ? colors.textMuted
                      : colors.textPrimary,
                  horizontal: horizontal,
                  onTap: onPlayAlert,
                ),
              ),
              const SizedBox(width: _spacing),
              button(
                _DeviceActionButton(
                  iconAsset: 'assets/ic/device/syncing.svg',
                  label: context.l10n.deviceActionReboot,
                  iconColor: colors.accent,
                  textColor: colors.textPrimary,
                  horizontal: horizontal,
                  onTap: onReboot,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _DeviceActionButton extends StatelessWidget {
  const _DeviceActionButton({
    this.iconAsset,
    this.icon,
    required this.label,
    required this.iconColor,
    required this.textColor,
    required this.horizontal,
    required this.onTap,
  }) : assert(iconAsset != null || icon != null);

  final String? iconAsset;
  final IconData? icon;
  final String label;
  final Color iconColor;
  final Color textColor;
  final bool horizontal;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.appColors.card,
      borderRadius: BorderRadius.circular(10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Semantics(
          button: true,
          enabled: onTap != null,
          label: label,
          excludeSemantics: true,
          child: Center(
            child: horizontal
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildIcon(),
                      const SizedBox(width: DeviceActionsRow._contentSpacing),
                      // Flexible, or the row lays the label out at its full
                      // width and it overflows the button instead of ending
                      // in its ellipsis. Loose, so a label that fits keeps
                      // its own width and the pair stays centred. #562.
                      Flexible(child: _buildLabel(maxLines: 1)),
                    ],
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildIcon(),
                      const SizedBox(height: DeviceActionsRow._contentSpacing),
                      // Whole, however many lines: the button grows to it.
                      _buildLabel(),
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildIcon() {
    return SizedBox(
      width: DeviceActionsRow._iconSize,
      height: DeviceActionsRow._iconSize,
      child: iconAsset != null
          ? QSvg(iconAsset!, color: iconColor)
          : Icon(icon, size: DeviceActionsRow._iconSize, color: iconColor),
    );
  }

  Widget _buildLabel({int? maxLines}) {
    return Text(
      label,
      maxLines: maxLines,
      textAlign: TextAlign.center,
      // Only with a line limit. With none, the engine treats an ellipsis as
      // a limit of one line and cuts any label that wraps - "Play Alert" in a
      // 100-wide button becomes "Play A…" - whatever `TextPainter.ellipsis`
      // says about the first line wider than the width.
      overflow: maxLines == null ? null : TextOverflow.ellipsis,
      style: TextStyle(
        color: textColor,
        fontSize: 14,
        fontWeight: FontWeight.w500,
      ),
    );
  }
}
