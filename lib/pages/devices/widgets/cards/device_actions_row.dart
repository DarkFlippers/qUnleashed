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
        // more than the square, and the row grows to hold it rather than the
        // label overflowing the button's bottom. `IntrinsicHeight` sizes the
        // row to the tallest button, never below the floor, and every button
        // fills that height, so a label that wraps in one button does not
        // leave the row ragged. #666. `stretch` says so; each button's
        // `Center` would take the whole height without it.
        return ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: horizontal ? 72.0 : buttonWidth,
          ),
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: _DeviceActionButton(
                    iconAsset: 'assets/ic/app/controller.svg',
                    label: context.l10n.deviceActionRemote,
                    iconColor: colors.accent,
                    textColor: colors.textPrimary,
                    horizontal: horizontal,
                    onTap: onRemoteControl,
                  ),
                ),
                const SizedBox(width: _spacing),
                Expanded(
                  child: _DeviceActionButton(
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
                Expanded(
                  child: _DeviceActionButton(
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
                      Flexible(child: _buildLabel()),
                    ],
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildIcon(),
                      const SizedBox(height: DeviceActionsRow._contentSpacing),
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

  /// One line ending in an ellipsis beside the icon (#562); whole under it,
  /// however many lines, since the row grows to hold it (#666).
  Widget _buildLabel() {
    return Text(
      label,
      maxLines: horizontal ? 1 : null,
      textAlign: TextAlign.center,
      // Only with the line limit. With none, the engine treats an ellipsis as
      // a limit of one line and cuts any label that wraps - "Play Alert" in a
      // 100-wide button at a text scale of 2 becomes "Play …" - whatever
      // `TextPainter.ellipsis` says about the first line wider than the width.
      overflow: horizontal ? TextOverflow.ellipsis : null,
      style: TextStyle(
        color: textColor,
        fontSize: 14,
        fontWeight: FontWeight.w500,
      ),
    );
  }
}
