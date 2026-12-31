import '../../../../services/localization/l10n.dart';

import 'dart:async';

import 'package:flipperlib/flipperlib.dart';
import 'package:flutter/material.dart';

import '../../../../components/cardlist.dart';
import '../../../../components/icon.dart';
import '../../../../theme/theme.dart';
import '../../../../services/connection/device_settings.dart';
import '../../../../services/guarded.dart';
import '../../../../services/logging.dart';

/// Row of two storage entry cards (Internal `/int` + External `/ext`) shown on
/// the archive screen. Subscribes to [FlipperClient.deviceInfoUpdates] — the
/// shared broadcast stream — and merges storage keys as they arrive.
class StorageUsageCards extends StatefulWidget {
  const StorageUsageCards({
    super.key,
    required this.client,
    required this.enabled,
    required this.onOpenInternal,
    required this.onOpenExternal,
  });

  /// The device this reads storage figures from.
  ///
  /// Required rather than defaulted: the archive page is the only builder,
  /// it sits inside a `DeviceScope` that already owns one, and a default
  /// would leave the widget untestable for the sake of nothing. ADR 0002.
  final FlipperClient client;

  final bool enabled;
  final VoidCallback onOpenInternal;
  final VoidCallback onOpenExternal;

  @override
  State<StorageUsageCards> createState() => _StorageUsageCardsState();
}

class _StorageUsageCardsState extends State<StorageUsageCards> {
  final DeviceSettings _settings = DeviceSettings.instance;
  StreamSubscription<Map<String, String>>? _sub;
  Map<String, String> _info = const {};

  @override
  void initState() {
    super.initState();
    _settings.addListener(_onSettingsChanged);
    unawaited(
      guarded('[StorageCards] load device settings', () => _settings.load()),
    );
    if (widget.enabled) _subscribe();
  }

  void _onSettingsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(covariant StorageUsageCards old) {
    super.didUpdateWidget(old);
    if (!widget.enabled && old.enabled) {
      _sub?.cancel();
      _sub = null;
      setState(() => _info = const {});
    } else if (widget.enabled &&
        (!old.enabled || widget.client != old.client)) {
      // The client can change under this now that it is passed in, and the
      // subscription belongs to the one it was opened on.
      _subscribe();
    }
  }

  @override
  void dispose() {
    _settings.removeListener(_onSettingsChanged);
    _sub?.cancel();
    super.dispose();
  }

  void _subscribe() {
    _sub?.cancel();
    // Seed from the session snapshot: storage.* is fetched once at connect and
    // never re-emits on a timer, so a screen opened after an automatic USB link
    // would otherwise stay blank until the next storage mutation.
    final snapshot = widget.client.deviceInfoWatchSnapshot;
    if (snapshot.isNotEmpty) _info = {..._info, ...snapshot};
    _sub = widget.client.deviceInfoUpdates.listen((data) {
      if (!mounted || data.isEmpty) return;
      setState(() => _info = {..._info, ...data});
    }, onError: (e) => LogService.info('[StorageCards] watchStorage: $e'));
  }

  double? _percent(String prefix) {
    final raw = _info['$prefix.used_percent'];
    if (raw != null) {
      final parsed = double.tryParse(raw.replaceAll('%', '').trim());
      if (parsed != null) return parsed.clamp(0.0, 100.0);
    }
    final used = int.tryParse(_info['$prefix.used_bytes'] ?? '');
    final total = int.tryParse(_info['$prefix.total_bytes'] ?? '');
    if (used != null && total != null && total > 0) {
      return (used / total * 100).clamp(0.0, 100.0);
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.enabled;
    final loading = enabled && _info.isEmpty;

    final extPercent = _percent('storage.sdcard');
    final extUsed = _info['storage.sdcard.used'];
    final intUsed = _info['storage.internal.used'];
    final showInternal = _settings.internalStorage;

    final entries = [
      if (showInternal)
        _StorageEntry(
          title: l10n.storageInternal,
          icon: Icons.smartphone,
          onTap: widget.onOpenInternal,
          // Modern firmware exposes no `/int` capacity (it is the SD card);
          // legacy firmware reports real total/free, giving a fill bar.
          percent: _percent('storage.internal'),
          usageText: intUsed,
        ),
      _StorageEntry(
        title: l10n.storageExternal,
        icon: Icons.sd_card,
        onTap: widget.onOpenExternal,
        percent: extPercent,
        usageText: extUsed,
      ),
    ];

    return GroupedCardGrid<_StorageEntry>(
      items: entries,
      crossAxisCount: entries.length,
      mainAxisExtent: null,
      wrapItems: false,
      itemBuilder: (context, e) => _StorageCard(
        title: e.title,
        icon: e.icon,
        enabled: enabled,
        loading: loading,
        onTap: e.onTap,
        percent: e.percent,
        usageText: e.usageText,
      ),
    );
  }
}

class _StorageEntry {
  const _StorageEntry({
    required this.title,
    required this.icon,
    required this.onTap,
    required this.percent,
    required this.usageText,
  });

  final String title;
  final IconData icon;
  final VoidCallback onTap;
  final double? percent;
  final String? usageText;
}

class _StorageCard extends StatelessWidget {
  const _StorageCard({
    required this.title,
    required this.icon,
    required this.enabled,
    required this.loading,
    required this.onTap,
    required this.percent,
    required this.usageText,
  });

  static const double _iconSize = 38;

  final String title;
  final IconData icon;
  final bool enabled;
  final bool loading;
  final VoidCallback onTap;
  final double? percent;
  final String? usageText;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final tint = enabled ? colors.accent : colors.textMuted;
    final badge = QIconBadgeStyle.of(context, tint, darkOpacity: 0.15);
    final barColor = (percent != null && percent! > 90)
        ? colors.danger
        : colors.accent;

    return Material(
      color: colors.card,
      borderRadius: GroupedCardCorners.of(context),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: enabled ? onTap : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Container(
                width: _iconSize,
                height: _iconSize,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: badge.background,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, size: 21, color: badge.foreground),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: enabled
                                  ? colors.textPrimary
                                  : colors.textMuted,
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          _usageLabel(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.textMuted,
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 7),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: LinearProgressIndicator(
                        value: _barValue(),
                        minHeight: 5,
                        color: barColor,
                        backgroundColor: colors.divider,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// `null` → indeterminate (loading). Internal has no capacity, so its bar
  /// rests at 0 once loaded; external reflects the real usage ratio.
  double? _barValue() {
    if (!enabled) return 0;
    if (percent != null) return (percent! / 100).clamp(0.0, 1.0);
    if (loading && usageText == null) return null;
    return 0;
  }

  String _usageLabel() {
    if (!enabled) return '—';
    if (usageText != null) return usageText!;
    return loading ? '…' : '';
  }
}
