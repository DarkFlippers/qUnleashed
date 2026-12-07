import 'package:flutter/material.dart';

import '../../../components/cardlist.dart';
import '../../../services/guarded.dart';
import '../../../services/localization/l10n.dart';
import '../../../theme/snow/scope.dart';
import '../../../theme/snow/settings.dart';
import '../../../theme/theme.dart';

class ThemeSettingsPage extends StatelessWidget {
  const ThemeSettingsPage({super.key});

  static String _subtitle(L10n s, QThemeMode mode) => switch (mode) {
    QThemeMode.firmware => s.themeModeFirmwareSubtitle,
    QThemeMode.system => s.themeModeSystemSubtitle,
    QThemeMode.dark => s.themeModeDarkSubtitle,
    QThemeMode.light => s.themeModeLightSubtitle,
  };

  Widget _row(
    BuildContext context, {
    required String title,
    required String subtitle,
    required Widget trailing,
  }) {
    final colors = context.appColors;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 14,
                  height: 1.2,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: TextStyle(
                  color: colors.textMuted,
                  fontSize: 12,
                  height: 1.2,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        trailing,
      ],
    );
  }

  Widget _modeTile(BuildContext context, QThemeMode mode, bool selected) {
    final colors = context.appColors;
    return _row(
      context,
      title: mode.label,
      subtitle: _subtitle(context.l10n, mode),
      trailing: Padding(
        padding: const EdgeInsets.only(right: 4),
        child: Icon(
          selected ? Icons.check_circle : Icons.circle_outlined,
          size: 22,
          color: selected ? colors.accent : colors.textMuted,
        ),
      ),
    );
  }

  /// `guarded`, for the reason `DiagnosticsSettingsPage._toggles` gives: the
  /// switch and the row both drop the future, and `persistSetting` not
  /// rejecting is not something to depend on.
  static Future<void> _setSnow(SnowSettings snow, bool next) => guarded(
    '[Theme] turning snow ${next ? 'on' : 'off'}',
    () => snow.setEnabled(next),
  );

  Widget _snowTile(BuildContext context, SnowSettings snow) {
    return _row(
      context,
      title: context.l10n.themeSnow,
      subtitle: context.l10n.themeSnowSubtitle,
      trailing: Switch(
        value: snow.enabled,
        activeThumbColor: context.appColors.accent,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        onChanged: (next) => _setSnow(snow, next),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = QAppThemeController.instance;
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final colors = context.appColors;
        // Null in a test that built no settings, and then there is no switch
        // to draw - see `SnowScope`.
        final snow = SnowScope.maybeOf(context);
        return Scaffold(
          backgroundColor: colors.background,
          appBar: AppBar(
            title: Text(context.l10n.settingsThemeTitle),
            backgroundColor: colors.background,
            surfaceTintColor: colors.transparent,
          ),
          body: ListView(
            padding: const EdgeInsets.symmetric(vertical: 10),
            children: [
              GroupedCardList<QThemeMode>(
                items: QThemeMode.values,
                onTap: (mode) =>
                    () => controller.setThemeMode(mode),
                itemBuilder: (context, mode) =>
                    _modeTile(context, mode, controller.themeMode == mode),
              ),
              if (snow != null) ...[
                const SizedBox(height: 10),
                GroupedCardList<SnowSettings>(
                  items: [snow],
                  onTap: (snow) =>
                      () => _setSnow(snow, !snow.enabled),
                  itemBuilder: _snowTile,
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}
