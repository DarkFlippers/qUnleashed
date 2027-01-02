import 'package:flutter/material.dart';

import '../../../../components/fit_text.dart';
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
                      // width and it overflows the button instead of getting
                      // smaller. Loose, so a label that fits keeps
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

  /// Always whole. Beside the icon it is one line, smaller if it has to be
  /// (#562); under it as many lines as it takes, since the row grows to hold
  /// them (#666), and smaller only for a word that is wider than the button.
  Widget _buildLabel() {
    final text = Text(
      label,
      textAlign: TextAlign.center,
      style: TextStyle(
        color: textColor,
        fontSize: 14,
        fontWeight: FontWeight.w500,
      ),
    );
    return horizontal
        ? FitText.line(alignment: Alignment.center, child: text)
        : FitText.words(alignment: Alignment.center, child: text);
  }
}
