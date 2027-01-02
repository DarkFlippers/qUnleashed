import 'dart:async';
import 'dart:io' as io;

import 'package:flutter/material.dart';

import '../../components/fit_text.dart';
import '../../components/archive/category.dart';
import '../../components/archive/models/key.dart';
import '../../components/filelist/empty_view.dart';
import '../../components/navigation.dart';
import '../../components/sensitive_surface.dart';
import '../../services/guarded.dart';
import '../../services/localization/l10n.dart';
import '../../services/logging.dart';
import '../../theme/theme.dart';
import 'overview/controller.dart';

final _uidSeparators = RegExp(r'[\s:]');

/// The MIFARE Classic dumps among [keys] whose name or UID holds [query], in
/// [keys]' order. Only a dump the archive has read the type of is one.
@visibleForTesting
List<ArchiveKey> mfcDumpsMatching(List<ArchiveKey> keys, String query) {
  final needle = query.trim().toLowerCase();
  // A UID is searched as typed or as the file spaces it.
  final hex = needle.replaceAll(_uidSeparators, '');
  return [
    for (final key in keys)
      if (key.meta?['device_type'] == 'Mifare Classic' &&
          (key.name.toLowerCase().contains(needle) ||
              (hex.isNotEmpty &&
                  (key.meta?['uid'] ?? '')
                      .replaceAll(' ', '')
                      .toLowerCase()
                      .contains(hex))))
        key,
  ];
}

/// Opens [MfcDumpPickerPage] over [archive]: the picked dump's name and text,
/// or null.
Future<({String name, String text})?> pickMfcDump(
  BuildContext context,
  ArchiveController archive,
) => pushPage<({String name, String text})>(
  context,
  (_) => MfcDumpPickerPage(archive: archive),
);

/// Picks a MIFARE Classic dump from the archive's copy of the Flipper's NFC
/// folder, which may hold hundreds of files of every kind.
class MfcDumpPickerPage extends StatefulWidget {
  const MfcDumpPickerPage({super.key, required this.archive});

  final ArchiveController archive;

  @override
  State<MfcDumpPickerPage> createState() => _MfcDumpPickerPageState();
}

class _MfcDumpPickerPageState extends State<MfcDumpPickerPage> {
  final _search = TextEditingController();

  /// A dump's type is in its metadata, parsed on demand and dropped at a full
  /// refresh: until it is parsed, no dumps means unknown, not none.
  bool _loadingMeta = true;

  ArchiveController get _archive => widget.archive;

  @override
  void initState() {
    super.initState();
    _archive.addListener(_onChanged);
    unawaited(
      guarded('[MfcDumpPicker] load meta', () async {
        try {
          await _archive.loadMetaForCategory(ArchiveCategory.nfc);
        } finally {
          if (mounted) setState(() => _loadingMeta = false);
        }
      }),
    );
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _archive.removeListener(_onChanged);
    _search.dispose();
    super.dispose();
  }

  void _sync() => unawaited(
    guarded(
      '[MfcDumpPicker] sync',
      () => _archive.syncCategory(ArchiveCategory.nfc),
    ),
  );

  Future<void> _pick(ArchiveKey key) async {
    final route = ModalRoute.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final unreadable = context.l10n.rkwDumpUnreadable(key.name);
    final String text;
    try {
      text = await io.File(key.localPath!).readAsString();
    } on Exception catch (e) {
      LogService.warn('[MfcDumpPicker] ${key.remotePath} unreadable: $e');
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(unreadable)));
      return;
    }
    // A second tap, or Back, while this read: the picker is gone, or going,
    // and a pop would close the page under it.
    if (!mounted || route?.isCurrent != true) return;
    Navigator.of(context).pop((name: key.name, text: text));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    final all = mfcDumpsMatching(_archive.keysFor(ArchiveCategory.nfc), '');
    final query = _search.text;
    final shown = query.isEmpty ? all : mfcDumpsMatching(all, query);
    final connected = _archive.isConnected;
    final canSync = connected && !_archive.syncing;
    final Widget body;
    if (shown.isNotEmpty) {
      body = ListView.builder(
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemCount: shown.length,
        itemBuilder: (context, i) {
          final key = shown[i];
          return ListTile(
            title: SensitiveText(
              key.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: colors.textPrimary),
            ),
            subtitle: Text(
              key.meta?['uid'] ?? '',
              style: TextStyle(color: colors.textMuted),
            ),
            trailing: Text(
              key.meta?['mifare_type'] ?? '',
              style: TextStyle(color: colors.textSecondary),
            ),
            onTap: () => guarded('[MfcDumpPicker] pick', () => _pick(key)),
          );
        },
      );
    } else if (all.isEmpty && (_loadingMeta || _archive.syncing)) {
      body = const Center(child: CircularProgressIndicator());
    } else {
      body = ArchiveEmptyView(
        icon: Icons.nfc_rounded,
        title: all.isEmpty ? l10n.rkwDumpPickEmpty : l10n.rkwDumpPickNoMatch,
        subtitle: all.isNotEmpty
            ? null
            : connected
            ? l10n.rkwDumpPickEmptyHint
            : l10n.mfErrorNotConnected,
        actionLabel: all.isEmpty && canSync ? l10n.commonSync : null,
        onAction: _sync,
      );
    }
    return Scaffold(
      backgroundColor: colors.background,
      appBar: AppBar(
        backgroundColor: colors.accent,
        foregroundColor: colors.onAccent,
        title: FitText.line(child: Text(l10n.rkwDumpPickTitle)),
        actions: [
          IconButton(
            tooltip: l10n.commonSync,
            onPressed: canSync ? _sync : null,
            icon: _archive.syncing
                ? SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: colors.onAccent,
                    ),
                  )
                : const Icon(Icons.sync_rounded),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: TextField(
              controller: _search,
              autocorrect: false,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: l10n.rkwDumpPickSearch,
                prefixIcon: const Icon(Icons.search_rounded),
              ),
            ),
          ),
          Expanded(child: body),
        ],
      ),
    );
  }
}
