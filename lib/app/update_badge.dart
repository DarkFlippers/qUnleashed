import 'package:flutter/material.dart';

import '../components/navigation.dart';
import '../pages/option/app_update_scope.dart';
import '../pages/option/pages/app_updates.dart';
import '../services/app_update/controller.dart';
import '../services/localization/l10n.dart';
import '../theme/theme.dart';
import 'nav_bar.dart';

/// The desktop rail's sign that a newer build is waiting.
///
/// Drawn only while one is: ChameLab's top-bar icon, in the one place every
/// desktop screen shares. Without it the only sign was a subtitle two screens
/// deep, and the point of the check is that a Windows user, who gets no push
/// notification, hears about a new build at all. Tapping it opens the screen
/// that installs it.
///
/// Listens to [AppUpdateScope] itself, so a check finishing rebuilds this
/// button and not the shell around it.
class AppUpdateRailBadge extends StatelessWidget {
  const AppUpdateRailBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final updates = AppUpdateScope.maybeOf(context);
    final latest = updates?.latest;
    final waiting =
        updates != null &&
        latest != null &&
        (updates.status == AppUpdateStatus.available ||
            updates.status == AppUpdateStatus.installFailed);
    if (!waiting) return const SizedBox.shrink();
    final colors = context.appColors;
    final label = context.l10n.appUpdateRailTooltip(latest.version.label);
    return Tooltip(
      message: label,
      child: Semantics(
        label: label,
        button: true,
        excludeSemantics: true,
        child: FlipperRailButton(
          item: FlipperRailItem(
            icon: Icon(
              Icons.system_update_alt_rounded,
              size: 22,
              color: colors.accent,
            ),
            color: colors.accent,
            selected: true,
            onTap: () =>
                pushPage<void>(context, (_) => const AppUpdatesSettingsPage()),
          ),
        ),
      ),
    );
  }
}
