import 'package:flutter/material.dart';

import '../../../components/cardlist.dart';
import '../../../components/open_url.dart';
import '../../../services/app_update/controller.dart';
import '../../../services/app_update/release_feed.dart';
import '../../../services/guarded.dart';
import '../../../services/localization/l10n.dart';
import '../../../theme/theme.dart';
import '../app_update_scope.dart';

/// The installed version, the update channel, and the update itself.
///
/// Draws [AppUpdateScope]'s controller and does no I/O of its own: every
/// fetch runs from a tap, through the controller. Reached only where the
/// controller is [AppUpdateController.supported] - the Settings tile is left
/// out everywhere else - but draws nothing rather than failing if opened
/// without one.
class AppUpdatesSettingsPage extends StatelessWidget {
  const AppUpdatesSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final updates = AppUpdateScope.maybeOf(context);
    return Scaffold(
      backgroundColor: colors.background,
      appBar: AppBar(
        title: Text(context.l10n.settingsAppUpdatesTitle),
        backgroundColor: colors.background,
        surfaceTintColor: colors.transparent,
      ),
      body: updates == null || !updates.supported
          ? const SizedBox.shrink()
          : ListView(
              padding: const EdgeInsets.symmetric(vertical: 10),
              children: [
                _StatusCard(updates: updates),
                const SizedBox(height: 10),
                _ChannelList(updates: updates),
              ],
            ),
    );
  }
}

class _ChannelList extends StatelessWidget {
  const _ChannelList({required this.updates});

  final AppUpdateController updates;

  static String _title(L10n l10n, AppUpdateChannel channel) =>
      switch (channel) {
        AppUpdateChannel.stable => l10n.appUpdateChannelStable,
        AppUpdateChannel.dev => l10n.appUpdateChannelDev,
      };

  static String _subtitle(L10n l10n, AppUpdateChannel channel) =>
      switch (channel) {
        AppUpdateChannel.stable => l10n.appUpdateChannelStableSubtitle,
        AppUpdateChannel.dev => l10n.appUpdateChannelDevSubtitle,
      };

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final l10n = context.l10n;
    return GroupedCardList<AppUpdateChannel>(
      title: l10n.appUpdateChannelGroup,
      items: AppUpdateChannel.values,
      // `guarded`, because the slot is a VoidCallback and the future would
      // otherwise be dropped - CLAUDE.md, #23. Disabled while an install is
      // under way, which the controller refuses anyway: a channel switch then
      // would clear the release the download is for.
      onTap: (channel) => updates.busy
          ? null
          : () => guarded(
              '[AppUpdate] switching to the ${channel.name} channel',
              () => updates.setChannel(channel),
            ),
      itemBuilder: (context, channel) {
        final selected = updates.channel == channel;
        return Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    _title(l10n, channel),
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 14,
                      height: 1.2,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    _subtitle(l10n, channel),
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
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Icon(
                selected ? Icons.check_circle : Icons.circle_outlined,
                size: 22,
                color: selected ? colors.accent : colors.textMuted,
              ),
            ),
          ],
        );
      },
    );
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({required this.updates});

  final AppUpdateController updates;

  String _status(L10n l10n) {
    final latest = updates.latest?.version.label ?? '';
    return switch (updates.status) {
      AppUpdateStatus.idle => l10n.appUpdateNotChecked,
      AppUpdateStatus.checking => l10n.appUpdateChecking,
      AppUpdateStatus.upToDate => l10n.appUpdateUpToDate,
      AppUpdateStatus.available => l10n.appUpdateAvailable(latest),
      AppUpdateStatus.checkFailed => l10n.appUpdateCheckFailed,
      AppUpdateStatus.downloading => switch (updates.progress) {
        null => l10n.appUpdateDownloading,
        final p => l10n.appUpdateDownloadingPercent((p * 100).floor()),
      },
      AppUpdateStatus.installing => l10n.appUpdateInstalling,
      AppUpdateStatus.installFailed => l10n.appUpdateInstallFailed,
    };
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final l10n = context.l10n;
    final status = updates.status;
    final offer = updates.offer;
    // Why the update cannot run in place, when it cannot: this copy was not
    // installed, or the release has no setup to run.
    final note = offer == null || updates.canInstall
        ? null
        : updates.installed
        ? l10n.appUpdateNoInstallerNote
        : l10n.appUpdatePortableNote;
    return GroupedCardList<int>(
      items: const [0],
      itemBuilder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.appUpdateInstalledVersion(updates.current?.label ?? ''),
            style: TextStyle(color: colors.textMuted, fontSize: 12),
          ),
          const SizedBox(height: 6),
          Text(
            _status(l10n),
            style: TextStyle(
              color:
                  status == AppUpdateStatus.checkFailed ||
                      status == AppUpdateStatus.installFailed
                  ? colors.danger
                  : colors.textPrimary,
              fontSize: 14,
              height: 1.25,
              fontWeight: FontWeight.w500,
            ),
          ),
          if (status == AppUpdateStatus.downloading ||
              status == AppUpdateStatus.installing) ...[
            const SizedBox(height: 10),
            LinearProgressIndicator(
              value: status == AppUpdateStatus.downloading
                  ? updates.progress
                  : null,
              color: colors.accent,
              backgroundColor: colors.divider,
            ),
          ],
          if (note != null) ...[
            const SizedBox(height: 8),
            Text(
              note,
              style: TextStyle(
                color: colors.textMuted,
                fontSize: 12,
                height: 1.25,
              ),
            ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (offer != null && updates.canInstall)
                _button(
                  context,
                  label: l10n.appUpdateInstall,
                  primary: true,
                  onPressed: () =>
                      guarded('[AppUpdate] installing', updates.install),
                ),
              if (offer != null)
                _button(
                  context,
                  label: l10n.appUpdateOpenReleasePage,
                  primary: !updates.canInstall,
                  onPressed: () => guarded(
                    '[AppUpdate] opening the release page',
                    () => openUrl(
                      context,
                      offer.pageUrl.toString(),
                      inApp: false,
                    ),
                  ),
                ),
              _button(
                context,
                label: l10n.appUpdateCheckNow,
                primary: false,
                onPressed: status == AppUpdateStatus.checking || updates.busy
                    ? null
                    : () =>
                          guarded('[AppUpdate] checking now', updates.checkNow),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _button(
    BuildContext context, {
    required String label,
    required bool primary,
    required VoidCallback? onPressed,
  }) {
    final colors = context.appColors;
    const style = TextStyle(fontSize: 13);
    const padding = EdgeInsets.symmetric(vertical: 12, horizontal: 18);
    if (primary) {
      return FilledButton(
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: colors.accent,
          foregroundColor: colors.onAccent,
          padding: padding,
        ),
        child: Text(label, style: style),
      );
    }
    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        foregroundColor: colors.textSecondary,
        side: BorderSide(color: colors.divider),
        padding: padding,
      ),
      child: Text(label, style: style),
    );
  }
}
