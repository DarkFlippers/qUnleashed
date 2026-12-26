import 'package:flutter/material.dart';

import '../../../components/cardlist.dart';
import '../../../components/choice_row.dart';
import '../../../components/icon.dart';
import '../../../services/guarded.dart';
import '../../../services/localization/l10n.dart';
import '../../../services/servers.dart';
import '../../../theme/theme.dart';
import '../server_scope.dart';

/// Where the app downloads from: which set of servers a session uses, and
/// the hosts typed per service under [ServerMode.custom].
///
/// The mode is one [ChoiceRow] per value of [ServerMode], the shape
/// `theme.dart` and `language.dart` give. The custom hosts are rows of their
/// own, drawn only while custom is chosen: a field nobody can see is a
/// setting nobody can correct, and the other three modes have nothing to
/// type.
class ConnectionSettingsPage extends StatelessWidget {
  const ConnectionSettingsPage({super.key});

  /// Per-mode title and subtitle, exhaustively - a new mode with no sentence
  /// here is a crash in debug and an empty row in release.
  (String, String) _modeText(L10n s, ServerMode mode) => switch (mode) {
    ServerMode.auto => (s.serverModeAutoTitle, s.serverModeAutoSubtitle),
    ServerMode.origin => (s.serverModeOriginTitle, s.serverModeOriginSubtitle),
    ServerMode.aperturefox => (
      s.serverModeApertureTitle,
      s.serverModeApertureSubtitle,
    ),
    ServerMode.custom => (s.serverModeCustomTitle, s.serverModeCustomSubtitle),
  };

  /// The service's row title, by its registry key.
  String _serviceTitle(L10n s, String service) => switch (service) {
    'catalog' => s.serverServiceCatalog,
    'ofw' => s.serverServiceOfw,
    'unleashed-index' => s.serverServiceUnleashedIndex,
    'unleashed-files' => s.serverServiceUnleashedFiles,
    _ => service,
  };

  Future<void> _selectMode(ServerSettings settings, ServerMode mode) => guarded(
    '[Connection] choosing server mode',
    () => settings.setMode(mode),
  );

  Future<void> _editHosts(
    BuildContext context,
    ServerSettings settings,
    ServerEntry entry,
  ) async {
    final l10n = context.l10n;
    final colors = context.appColors;
    final current = settings.customHostsFor(entry.service) ?? entry.hosts;
    final typed = await showDialog<String>(
      context: context,
      builder: (c) => _HostsDialog(
        title: _serviceTitle(l10n, entry.service),
        initial: current.join(', '),
        colors: colors,
      ),
    );
    if (typed == null) return;
    final hosts = [
      for (final host in typed.split(RegExp('[,\\s]+')))
        if (host.trim().isNotEmpty) host.trim(),
    ];
    await guarded('[Connection] typing custom hosts', () async {
      await settings.setCustomHosts(entry.service, hosts);
    });
  }

  /// The hosts a service would use right now - the typed ones when there are
  /// any, the registry's otherwise - drawn under the service's name.
  String _hostsSubtitle(ServerSettings settings, ServerEntry entry) {
    final hosts = settings.customHostsFor(entry.service) ?? entry.hosts;
    return hosts.join(', ');
  }

  /// One typed-hosts row: the service's name, the hosts it would use right
  /// now, and the edit mark. Not a [ChoiceRow]: these are fields to correct,
  /// not alternatives to choose between - a radio mark would promise a
  /// choice the row does not offer.
  Widget _hostsTile(
    BuildContext context,
    ServerSettings settings,
    ServerEntry entry,
  ) {
    final colors = context.appColors;
    final l10n = context.l10n;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _serviceTitle(l10n, entry.service),
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 14,
                  height: 1.2,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                _hostsSubtitle(settings, entry),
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
          child: QIcon(
            asset: 'assets/ic/action/edit.svg',
            color: colors.textMuted,
            size: 18,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final l10n = context.l10n;
    final settings = ServerScope.of(context);
    final custom = settings.mode == ServerMode.custom;
    return Scaffold(
      backgroundColor: colors.background,
      appBar: AppBar(
        title: Text(l10n.settingsConnectionTitle),
        backgroundColor: colors.background,
        surfaceTintColor: colors.transparent,
      ),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 10),
        children: [
          GroupedCardList<ServerMode>(
            items: ServerMode.values,
            onTap: (mode) =>
                () => _selectMode(settings, mode),
            itemBuilder: (context, mode) {
              final (title, subtitle) = _modeText(context.l10n, mode);
              return ChoiceRow(
                title: title,
                subtitle: subtitle,
                selected: settings.mode == mode,
              );
            },
          ),
          if (custom) ...[
            const SizedBox(height: 10),
            GroupedCardList<ServerEntry>(
              items: kServerEntries,
              onTap: (entry) =>
                  () => _editHosts(context, settings, entry),
              itemBuilder: (context, entry) =>
                  _hostsTile(context, settings, entry),
            ),
          ],
        ],
      ),
    );
  }
}

/// The hosts dialog, which owns the field's controller.
///
/// Stateful for the controller's lifetime alone, the way the paint editor's
/// `_NamePrompt` is: a controller disposed at the `showDialog` call site is
/// still being rebuilt in by the route's exit transition, and the
/// `ChangeNotifier` throws for it.
class _HostsDialog extends StatefulWidget {
  const _HostsDialog({
    required this.title,
    required this.initial,
    required this.colors,
  });

  final String title;

  /// What the field starts with: the hosts the service would use right now.
  final String initial;

  final QAppColors colors;

  @override
  State<_HostsDialog> createState() => _HostsDialogState();
}

class _HostsDialogState extends State<_HostsDialog> {
  late final TextEditingController _ctrl = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = widget.colors;
    return AlertDialog(
      backgroundColor: colors.dialogBackground,
      title: Text(widget.title, style: TextStyle(color: colors.dialogText)),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        style: TextStyle(color: colors.dialogText),
        decoration: InputDecoration(
          hintText: l10n.connectionHostsHint,
          hintStyle: TextStyle(color: colors.textMuted),
        ),
        onSubmitted: (v) => Navigator.pop(context, v.trim()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.commonCancel),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, _ctrl.text.trim()),
          child: Text(l10n.commonSave),
        ),
      ],
    );
  }
}
