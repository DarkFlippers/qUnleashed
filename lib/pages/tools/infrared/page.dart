import 'dart:async';

import 'package:flutter/material.dart';

import '../../../components/dialogs/storage_permission.dart';
import '../../../components/permission_notice.dart';
import '../../../services/localization/l10n.dart';
import '../../../services/permissions/permission.dart';
import '../../../theme/theme.dart';

import 'package:qunleashed/components/appbar.dart';
import 'package:qunleashed/components/format.dart';
import 'package:qunleashed/components/icon.dart';
import 'package:qunleashed/theme/colors/category.dart';

import '../../../components/navigation.dart';
import '../../../components/notification.dart';
import 'controller.dart';
import 'file_page.dart';
import 'models.dart';
import 'settings_dialog.dart';
import 'widgets/ir_search_field.dart';
import '../../devices/device_scope.dart';

import 'package:flipperlib/flipperlib.dart';

const _infraredAsset = 'assets/ic/fileformat/ir.svg';

class IrLibPage extends StatefulWidget {
  const IrLibPage({super.key, required this.client, this.controller});

  /// The Flipper a send from this library goes to. Required rather than
  /// defaulted: every route into here is built with a context that has a
  /// DeviceScope above it. ADR 0002.
  final FlipperClient client;

  /// The library's controller, made elsewhere - for a test, which has to say
  /// where the library is listed from. The page owns it all the same: it
  /// initializes it and disposes of it. A send goes to the controller's own
  /// client, and [client] is then not read. The app passes none, and the page
  /// makes its own for [client].
  final IrLibController? controller;

  @override
  State<IrLibPage> createState() => _IrLibPageState();
}

class _IrLibPageState extends State<IrLibPage> {
  late final IrLibController _ctrl =
      widget.controller ?? IrLibController(client: widget.client);
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _ctrl.initialize();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  bool get _canPop => _ctrl.searchQuery.isEmpty && !_ctrl.canGoUp;

  void _handlePop() {
    if (_ctrl.searchQuery.isNotEmpty) {
      _searchCtrl.clear();
      _ctrl.clearSearch();
      return;
    }
    if (_ctrl.canGoUp) {
      _ctrl.goUp();
    }
  }

  void _openEntry(IrEntry entry) {
    if (entry.isDir) {
      _ctrl.openPath(entry.path);
      return;
    }
    if (!entry.isIrFile) {
      context.showNotification(
        context.l10n.irUnsupportedFile(entry.name),
        type: QNotificationType.warning,
      );
      return;
    }
    // Only the file branch, and the directory one is not covered rather than
    // not affected: `openPath` re-lists, and the cache it can short-circuit on
    // is not populated until the first listing lands, so a second tap on a
    // folder does fetch again. It replaces the view instead of stacking on it,
    // which is why it is the lesser half and why a push guard cannot answer it
    // - the page is still on top. It wants what the file manager's listing got
    // and has not had it. #244.
    pushPage(context, (_) => IrLibFilePage(controller: _ctrl, entry: entry));
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    // **The `PopScope` inside the builder**, which runs whenever the folder
    // or the search moves. Outside it, `canPop` was read in this `build`, which
    // nothing runs again when they do: it kept the value it had at the root
    // with no search - `true` - and back closed the library from any folder
    // and over any search. #561.
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, _) {
        return PopScope(
          canPop: _canPop,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            _handlePop();
          },
          child: Scaffold(
            backgroundColor: colors.background,
            appBar: QPageAppBar(
              client: DeviceScope.clientOf(context),
              title: _ctrl.title,
              backgroundColor: colors.accent,
              foregroundColor: colors.onAccent,
              leading: _ctrl.canGoUp
                  ? IconButton(
                      icon: const Icon(Icons.arrow_back),
                      onPressed: () => _ctrl.goUp(),
                    )
                  : null,
              actions: [
                IconButton(
                  tooltip: context.l10n.irRefresh,
                  icon: const Icon(Icons.refresh),
                  onPressed: _ctrl.loading ? null : _ctrl.refresh,
                ),
                IconButton(
                  tooltip: context.l10n.irSourceSettings,
                  icon: const Icon(Icons.settings_outlined),
                  onPressed: () => IrLibSettingsDialog.show(context, _ctrl),
                ),
              ],
            ),
            body: SafeArea(
              top: false,
              child: Column(
                children: [
                  IrSearchField(
                    controller: _searchCtrl,
                    hintText: context.l10n.irSearchWhole,
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
                    onSubmitted: (q) => _ctrl.startSearch(q),
                    onClear: _ctrl.clearSearch,
                  ),
                  // The actionable half of a storage denial. The partial-search
                  // sentence below says a list may be short; it does not say why
                  // or offer a way out, and this is the page where a denied
                  // permission is most visible - a local library reads as absent
                  // because the folder cannot be listed. The same notice Archive
                  // and Settings -> Storage mount. #351.
                  PermissionNotice(
                    permission: AppPermission.storage,
                    severity: PermissionNoticeSeverity.blocking,
                    padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
                    title: context.l10n.permissionStorageDeniedTitle,
                    body: context.l10n.permissionStorageDeniedIrLibrary,
                    actionLabel: context.l10n.permissionStorageGrant,
                    onAction: () => unawaited(promptStorageAccess(context)),
                  ),
                  Expanded(child: _buildBody(context)),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildBody(BuildContext context) {
    final colors = context.appColors;
    if (_ctrl.searching) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(color: colors.accent),
              const SizedBox(height: 14),
              Text(
                context.l10n.irSearching,
                style: TextStyle(color: colors.textPrimary),
              ),
              const SizedBox(height: 4),
              Text(
                _ctrl.searchProgressPath,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: colors.textMuted, fontSize: 12),
              ),
            ],
          ),
        ),
      );
    }

    final isSearch = _ctrl.searchQuery.isNotEmpty;
    final source = isSearch ? _ctrl.searchResults : _ctrl.entries;
    final list = source.where((e) => e.isDir || e.isIrFile).toList();

    if (_ctrl.loading) {
      return Center(child: CircularProgressIndicator(color: colors.accent));
    }
    if (_ctrl.error != null && list.isEmpty) {
      return _ErrorView(message: _ctrl.error!, onRetry: _ctrl.refresh);
    }
    if (list.isEmpty) {
      return _EmptyView(
        title: isSearch
            ? context.l10n.irNoMatchesFor(_ctrl.searchQuery)
            : context.l10n.irEmptyFolder,
        // The case this matters most in: a search that found nothing
        // because a folder near the root would not list reads as a
        // library with no match for the query, which is a different
        // and wrong answer. #351.
        subtitle: isSearch && _ctrl.searchWasPartial
            ? context.l10n.irSearchPartial
            : null,
      );
    }

    return RefreshIndicator(
      color: colors.accent,
      onRefresh: () async {
        if (isSearch) {
          await _ctrl.startSearch(_ctrl.searchQuery);
        } else {
          await _ctrl.refresh();
        }
      },
      child: ListView.builder(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 10),
        itemCount: list.length + (isSearch ? 1 : 0),
        itemBuilder: (context, i) {
          if (isSearch && i == 0) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(6, 6, 6, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    context.l10n.irResultCount(list.length, _ctrl.searchQuery),
                    style: TextStyle(color: colors.textMuted, fontSize: 12),
                  ),
                  // Beside the count, because the count is the claim this
                  // qualifies: a pruned subtree makes it an undercount.
                  if (_ctrl.searchWasPartial) ...[
                    const SizedBox(height: 4),
                    Text(
                      context.l10n.irSearchPartial,
                      style: TextStyle(
                        color: colors.danger,
                        fontSize: 12,
                        height: 1.3,
                      ),
                    ),
                  ],
                ],
              ),
            );
          }
          final entry = list[isSearch ? i - 1 : i];
          return _IrEntryCard(entry: entry, onTap: () => _openEntry(entry));
        },
      ),
    );
  }
}

class _IrEntryCard extends StatelessWidget {
  const _IrEntryCard({required this.entry, required this.onTap});

  final IrEntry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final infraredColor = ArchiveCategoryColor.infrared.color;
    final badge = QIconBadgeStyle.of(
      context,
      entry.isDir ? colors.textMuted : infraredColor,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Material(
        color: colors.card,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: badge.background,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: entry.isDir
                      ? Icon(
                          Icons.folder_outlined,
                          color: badge.foreground,
                          size: 22,
                        )
                      : QSvg(
                          _infraredAsset,
                          width: 22,
                          height: 22,
                          color: badge.foreground,
                        ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        entry.isDir
                            ? context.l10n.irFolder
                            : context.l10n.irFileSubtitle(
                                _formatSize(entry.size),
                              ),
                        style: TextStyle(color: colors.textMuted, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                Icon(
                  entry.isDir ? Icons.chevron_right : Icons.download_outlined,
                  color: colors.textMuted,
                  size: 22,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _formatSize(int size) {
    if (size <= 0) return 'вЂ”';
    return formatBytes(size, gigabytes: false);
  }
}

class _EmptyView extends StatelessWidget {
  const _EmptyView({required this.title, this.subtitle});
  final String title;

  /// A qualifier under the title, for when the emptiness itself is in
  /// doubt rather than a plain fact.
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.folder_open, size: 48, color: colors.textMuted),
            const SizedBox(height: 12),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(color: colors.textPrimary, fontSize: 15),
            ),
            if (subtitle != null) ...[
              const SizedBox(height: 8),
              Text(
                subtitle!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: colors.danger,
                  fontSize: 13,
                  height: 1.3,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cloud_off, size: 44, color: colors.danger),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(color: colors.textPrimary),
            ),
            const SizedBox(height: 14),
            FilledButton(onPressed: onRetry, child: const Text('Retry')),
          ],
        ),
      ),
    );
  }
}
