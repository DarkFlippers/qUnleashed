import 'package:flutter/material.dart';

import '../../../components/cardlist.dart';
import '../../../services/guarded.dart';
import '../../../services/localization/l10n.dart';
import '../../../services/servers.dart';
import '../../../theme/theme.dart';
import '../server_scope.dart';

class ConnectionSettingsPage extends StatelessWidget {
  const ConnectionSettingsPage({super.key});

  Future<void> _setMirrors(ServerSettings settings, bool value) => guarded(
    '[Proxy] changing proxy servers',
    () => settings.setUseMirrors(value),
  );

  Widget _tile(BuildContext context, ServerSettings settings) {
    final colors = context.appColors;
    final l10n = context.l10n;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                l10n.proxySwitchTitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 14,
                  height: 1.2,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                l10n.proxySwitchSubtitle,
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
        Switch(
          value: settings.useMirrors,
          activeThumbColor: colors.accent,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          onChanged: (next) => _setMirrors(settings, next),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final l10n = context.l10n;
    final settings = ServerScope.of(context);
    return Scaffold(
      backgroundColor: colors.background,
      appBar: AppBar(
        title: Text(l10n.settingsProxyTitle),
        backgroundColor: colors.background,
        surfaceTintColor: colors.transparent,
      ),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 10),
        children: [
          GroupedCardList<bool>(
            items: <bool>[settings.useMirrors],
            onTap: (value) =>
                () => _setMirrors(settings, !value),
            itemBuilder: (context, _) => _tile(context, settings),
          ),
          const SizedBox(height: 10),
          GroupedCardList<ServerEntry>(
            title: l10n.builtInProxiesTitle,
            items: [
              for (final entry in kServerEntries)
                if (entry.hosts.length > 1) entry,
            ],
            itemBuilder: (context, entry) =>
                _ProxyLink(entry: entry, enabled: settings.useMirrors),
          ),
        ],
      ),
    );
  }
}

class _ProxyLink extends StatelessWidget {
  const _ProxyLink({required this.entry, required this.enabled});

  final ServerEntry entry;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final accent = enabled ? colors.accent : colors.textMuted;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          entry.hosts.first,
          style: TextStyle(color: colors.textMuted, fontSize: 11, height: 1.2),
        ),
        const SizedBox(height: 2),
        Text(
          entry.hosts[1],
          style: TextStyle(
            color: accent,
            fontSize: 12.5,
            height: 1.2,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}
