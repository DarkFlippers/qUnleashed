import 'dart:async';

import 'package:flutter/material.dart';

import '../../../components/cardlist.dart';
import '../../../components/changelog_renderer.dart';
import '../../../components/dialogs/confirm.dart';
import '../../../components/navigation.dart';
import '../../../components/open_url.dart';
import '../../../services/app_update/controller.dart';
import '../../../services/app_update/release_feed.dart';
import '../../../services/flipper_activity.dart';
import '../../../services/guarded.dart';
import '../../../services/localization/l10n.dart';
import '../../../services/logging.dart';
import '../../../theme/theme.dart';
import '../app_update_scope.dart';

/// The installed version, the update channel, and the update itself.
///
/// Draws [AppUpdateScope]'s controller and does no I/O of its own: every
/// fetch runs from a tap, through the controller. Reached only where the
/// controller is [AppUpdateController.supported] - from the Settings tile,
/// which is left out everywhere else, and from the update prompt's Settings
/// button - but draws nothing rather than failing if opened without one.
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

  static (String, String) _text(L10n l10n, AppUpdateChannel channel) =>
      switch (channel) {
        AppUpdateChannel.stable => (
          l10n.appUpdateChannelStable,
          l10n.appUpdateChannelStableSubtitle,
        ),
        AppUpdateChannel.dev => (
          l10n.appUpdateChannelDev,
          l10n.appUpdateChannelDevSubtitle,
        ),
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
        final (title, subtitle) = _text(l10n, channel);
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

/// What [updates] is doing, as one sentence: the status line of the App
/// updates screen and of the update prompt, and the rail badge's label while
/// an update downloads or installs.
String appUpdateStatusText(L10n l10n, AppUpdateController updates) =>
    switch (updates.status) {
      AppUpdateStatus.idle => l10n.appUpdateNotChecked,
      AppUpdateStatus.checking => l10n.appUpdateChecking,
      AppUpdateStatus.upToDate => l10n.appUpdateUpToDate,
      AppUpdateStatus.available => l10n.appUpdateAvailable(
        updates.offer?.version.label ?? '',
      ),
      AppUpdateStatus.checkFailed => l10n.appUpdateCheckFailed,
      AppUpdateStatus.downloading => switch (updates.progress) {
        null => l10n.appUpdateDownloading,
        final p => l10n.appUpdateDownloadingPercent((p * 100).floor()),
      },
      AppUpdateStatus.installing => l10n.appUpdateInstalling,
      AppUpdateStatus.installFailed => l10n.appUpdateInstallFailed,
      AppUpdateStatus.incomplete => l10n.appUpdateIncomplete,
    };

/// Why the update on offer cannot run in place, when it cannot: this copy was
/// not installed, or the release has no setup to run. Null when it can, and
/// when nothing is on offer.
String? _cannotInstallNote(L10n l10n, AppUpdateController updates) =>
    updates.offer == null || updates.canInstall
    ? null
    : l10n.appUpdatePortableNote;

bool _failed(AppUpdateStatus status) =>
    status == AppUpdateStatus.checkFailed ||
    status == AppUpdateStatus.installFailed;

/// Starts [updates]' install, first asking when the app is busy with the
/// Flipper: it closes for the setup, and what is running ends with it.
Future<void> _install(BuildContext context, AppUpdateController updates) =>
    guarded('[AppUpdate] installing', () async {
      final stops = updates.wouldStop;
      if (stops.isNotEmpty) {
        final l10n = context.l10n;
        final go = await QConfirmDialog.show(
          context,
          title: l10n.appUpdateStopsTitle,
          message: [
            l10n.appUpdateStopsBody,
            for (final work in stops) '•  ${_stopsLabel(l10n, work)}',
          ].join('\n'),
          confirmLabel: l10n.appUpdateStopsConfirm,
        );
        if (!go) return;
      }
      await updates.install();
    });

String _stopsLabel(L10n l10n, FlipperWork work) => switch (work) {
  FlipperWork.fileTransfer => l10n.appUpdateStopsFileTransfer,
  FlipperWork.firmwareUpdate => l10n.appUpdateStopsFirmwareUpdate,
  FlipperWork.appInstall => l10n.appUpdateStopsAppInstall,
  FlipperWork.keyRecovery => l10n.appUpdateStopsKeyRecovery,
};

/// Opens [release]'s page outside the app, where its files can be downloaded
/// by hand.
Future<void> _openReleasePage(BuildContext context, ReleaseCandidate release) =>
    guarded(
      '[AppUpdate] opening the release page',
      () => openUrl(context, release.pageUrl.toString(), inApp: false),
    );

/// The download's progress: [AppUpdateController.progress], so an open-ended
/// bar before its size is known and once it is installing.
class _UpdateProgress extends StatelessWidget {
  const _UpdateProgress({required this.updates});

  final AppUpdateController updates;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return LinearProgressIndicator(
      value: updates.progress,
      color: colors.accent,
      backgroundColor: colors.divider,
    );
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({required this.updates});

  final AppUpdateController updates;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final l10n = context.l10n;
    final status = updates.status;
    final offer = updates.offer;
    final note = _cannotInstallNote(l10n, updates);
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
            appUpdateStatusText(l10n, updates),
            style: TextStyle(
              color: _failed(status) ? colors.danger : colors.textPrimary,
              fontSize: 14,
              height: 1.25,
              fontWeight: FontWeight.w500,
            ),
          ),
          if (updates.busy) ...[
            const SizedBox(height: 10),
            _UpdateProgress(updates: updates),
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
              if (updates.canInstall)
                _button(
                  context,
                  label: l10n.appUpdateInstall,
                  primary: true,
                  onPressed: () => _install(context, updates),
                ),
              if (offer != null)
                _button(
                  context,
                  label: l10n.appUpdateOpenReleasePage,
                  primary: !updates.canInstall,
                  onPressed: () => _openReleasePage(context, offer),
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

/// Offers [updates]' newer build over whatever screen is open: what the rail
/// badge opens.
///
/// The badge is the one sign of a newer build a Windows user sees without
/// going looking, and following it should not take them away from the screen
/// they are on. So the update runs from here, over that screen, and the App
/// updates screen - for the channel, or to check again - is behind the
/// Settings button. Stays open through the download, drawing its progress,
/// and through a failure, saying so; once the update window is up, the app
/// closes from under it. Closing it cancels nothing.
///
/// Shows the release's notes when they have been read, and reads them again
/// on opening if the check could not.
///
/// [renderHtml] stands in for the markdown-to-HTML pass, for tests: no input
/// is known to make [buildChangelogHtml] throw, so the fallback for when it
/// does is not reachable from a test any other way. A parameter rather than a
/// global, as on the firmware changelog page, so that nothing can replace
/// the renderer for the whole process.
Future<void> showAppUpdatePrompt(
  BuildContext context,
  AppUpdateController updates, {
  @visibleForTesting String Function(String source)? renderHtml,
}) {
  unawaited(
    guarded('[AppUpdate] reading the release notes', updates.loadNotes),
  );
  return showDialog<void>(
    context: context,
    builder: (_) => _AppUpdatePrompt(updates: updates, renderHtml: renderHtml),
  );
}

/// The release notes in the prompt: a box that grows with them up to
/// [maxHeight] and scrolls past it, so a release with seventy-four notes, as
/// 0.16.0 had, does not push the buttons off the window, and a dev build with
/// two does not sit in a box mostly empty.
class _ReleaseNotes extends StatefulWidget {
  const _ReleaseNotes({required this.notes, this.renderHtml});

  final String notes;
  final String Function(String source)? renderHtml;

  /// Tall enough for a typical dev build's notes whole and a few of a
  /// release's.
  static const double maxHeight = 280;

  /// The notes' own width rather than the title's: prose read at the title's
  /// width would wrap every few words.
  static const double width = 520;

  @override
  State<_ReleaseNotes> createState() => _ReleaseNotesState();
}

class _ReleaseNotesState extends State<_ReleaseNotes> {
  final _scroll = ScrollController();

  /// The notes as drawn, kept and handed back unchanged by [build], so that
  /// the prompt's rebuild at every step of a download does not lay them out
  /// again: each new `Html` widget is a new parser, and laying out 0.16.0's
  /// notes - past 20 KB - took 80 ms in a debug build. Null until the first
  /// build after the notes or the theme change.
  Widget? _body;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The colours it was drawn in may have changed.
    _body = null;
  }

  @override
  void didUpdateWidget(_ReleaseNotes oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.notes != oldWidget.notes) _body = null;
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// The notes as Markdown rendered, or as the plain text they arrived as
  /// when rendering them throws.
  Widget _draw(QAppColors colors) {
    try {
      return ChangelogRenderer(
        html: (widget.renderHtml ?? buildChangelogHtml)(widget.notes),
        textColor: colors.dialogText,
        mutedColor: colors.dialogMuted,
        compact: true,
      );
    } catch (e, st) {
      // Error, as on the firmware changelog page: no input is known to make
      // the markdown pass throw, so a throw is this app's own and would be
      // everyone's.
      LogService.error(
        '[AppUpdate] release notes render failed: '
        '${LogService.describe(e, st)}',
      );
      return Text(widget.notes, style: TextStyle(color: colors.dialogText));
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final body = _body ??= _draw(colors);
    return Container(
      width: _ReleaseNotes.width,
      constraints: const BoxConstraints(maxHeight: _ReleaseNotes.maxHeight),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        border: Border.all(color: colors.dialogDivider),
        borderRadius: BorderRadius.circular(8),
      ),
      // Always drawn: on a desktop nothing else says the box scrolls, and
      // the notes cut off at its edge read as the whole of them.
      child: Scrollbar(
        controller: _scroll,
        thumbVisibility: true,
        child: SingleChildScrollView(
          controller: _scroll,
          padding: const EdgeInsets.fromLTRB(14, 12, 18, 4),
          child: body,
        ),
      ),
    );
  }
}

class _AppUpdatePrompt extends StatelessWidget {
  const _AppUpdatePrompt({required this.updates, this.renderHtml});

  final AppUpdateController updates;
  final String Function(String source)? renderHtml;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final l10n = context.l10n;
    final navigator = Navigator.of(context);
    final muted = TextStyle(
      color: colors.dialogMuted,
      fontSize: 12,
      height: 1.25,
    );

    // Pops the prompt, then hands [next] the navigator's context rather than
    // the prompt's: the prompt's route stops being current the instant it is
    // popped, and `pushPage` refuses to push from a route that is not.
    void closeThen(void Function(BuildContext) next) {
      navigator.pop();
      next(navigator.context);
    }

    return ListenableBuilder(
      listenable: updates,
      builder: (context, _) {
        final status = updates.status;
        final offer = updates.offer;
        // What the prompt is about: the newer build, also while it installs.
        // Null once there is none - the release went away, and the check after
        // it is running, found nothing newer - from every release, or only
        // from those it could read - or failed, and the prompt then says only
        // that.
        final release = updates.latest;
        final note = _cannotInstallNote(l10n, updates);
        final notes = updates.releaseNotes;
        return AlertDialog(
          title: Text(
            release == null
                ? l10n.settingsAppUpdatesTitle
                : l10n.appUpdateRailTooltip(release.version.label),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.appUpdateInstalledVersion(updates.current?.label ?? ''),
                style: muted,
              ),
              // Flexible, so on a window too short for the box at its full
              // height it gives way rather than the dialog overflowing.
              if (notes != null) ...[
                const SizedBox(height: 12),
                Flexible(
                  child: _ReleaseNotes(notes: notes, renderHtml: renderHtml),
                ),
              ],
              // "Available" is what the title says already.
              if (status != AppUpdateStatus.available) ...[
                const SizedBox(height: 8),
                Text(
                  appUpdateStatusText(l10n, updates),
                  style: TextStyle(
                    color: _failed(status) ? colors.danger : colors.dialogText,
                    fontSize: 14,
                    height: 1.25,
                  ),
                ),
              ],
              // The failure says "or download it from the release page", and
              // for a failure that repeats on every try - a checksum the
              // published file never matches, a file the release lists and does
              // not have - that page is the only way on. Only beside Update:
              // when this copy cannot install, the release page is the main
              // button already.
              if (status == AppUpdateStatus.installFailed &&
                  offer != null &&
                  updates.canInstall)
                TextButton(
                  style: TextButton.styleFrom(padding: EdgeInsets.zero),
                  onPressed: () =>
                      closeThen((context) => _openReleasePage(context, offer)),
                  child: Text(l10n.appUpdateOpenReleasePage),
                ),
              if (updates.busy) ...[
                const SizedBox(height: 10),
                _UpdateProgress(updates: updates),
              ],
              if (note != null) ...[
                const SizedBox(height: 8),
                Text(note, style: muted),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => navigator.pop(),
              child: Text(
                release == null ? l10n.commonClose : l10n.appUpdatePromptLater,
              ),
            ),
            TextButton(
              onPressed: () => closeThen(
                (context) => pushPage<void>(
                  context,
                  (_) => const AppUpdatesSettingsPage(),
                ),
              ),
              child: Text(l10n.appUpdatePromptSettings),
            ),
            // Kept through the install, disabled. Removed, it would let
            // Settings move into the place the user just pressed.
            if (updates.canInstall || updates.busy)
              FilledButton(
                onPressed: updates.canInstall
                    ? () => _install(context, updates)
                    : null,
                child: Text(l10n.appUpdateInstall),
              )
            else if (offer != null)
              FilledButton(
                onPressed: () =>
                    closeThen((context) => _openReleasePage(context, offer)),
                child: Text(l10n.appUpdateOpenReleasePage),
              ),
          ],
        );
      },
    );
  }
}
