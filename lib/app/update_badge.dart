import 'package:flutter/material.dart';

import '../pages/option/app_update_scope.dart';
import '../pages/option/pages/app_updates.dart';
import '../services/localization/l10n.dart';
import '../theme/theme.dart';
import 'nav_bar.dart';

/// The desktop rail's sign that a newer build is waiting.
///
/// Drawn only while one is, or while it installs: a button filled with the
/// accent colour at the foot of the navigation rail, which the shell's screens
/// show while the window is wider than it is tall. Without it the only sign
/// was a subtitle two screens deep, and the point of the check is that a
/// Windows user, who gets no push notification, hears about a new build at
/// all. Tapping it opens the update prompt. While an update runs, the icon is
/// a progress ring: the download's fraction once its size is known, and an
/// open-ended spinner before that and once the setup has started.
///
/// Listens to [AppUpdateScope] itself, so a check finishing rebuilds this
/// button and not the shell around it.
class AppUpdateRailBadge extends StatelessWidget {
  const AppUpdateRailBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final updates = AppUpdateScope.maybeOf(context);
    final release = updates?.offer ?? updates?.installing;
    if (updates == null || release == null) return const SizedBox.shrink();
    final colors = context.appColors;
    final label = updates.busy
        ? appUpdateStatusText(context.l10n, updates)
        : context.l10n.appUpdateRailTooltip(release.version.label);
    // One node for a screen reader, the way Material's own buttons make it:
    // this label, with the button's tap and keyboard focus merged in. Not the
    // tooltip, which says the same, nor the ring's percentage, which the
    // label already gives.
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: Semantics(
        container: true,
        button: true,
        label: label,
        child: FlipperRailButton(
          item: FlipperRailItem(
            icon: ExcludeSemantics(
              child: updates.busy
                  ? SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(
                        value: updates.progress,
                        strokeWidth: 2.5,
                        color: colors.onAccent,
                      ),
                    )
                  : Icon(
                      Icons.system_update_alt_rounded,
                      size: 22,
                      color: colors.onAccent,
                    ),
            ),
            color: colors.accent,
            selected: false,
            filled: true,
            onTap: () => showAppUpdatePrompt(context, updates),
          ),
        ),
      ),
    );
  }
}
