import '../../../components/fit_text.dart';
import '../../../services/localization/l10n.dart';

import 'dart:io';

import 'package:flutter/material.dart';

import '../../../components/cardlist.dart';
import '../../../components/icon.dart';
import '../../../components/navigation.dart';
import '../../../theme/colors/category.dart';
import '../../../theme/theme.dart';
import '../../../services/assembler/controller.dart';
import '../paint/manager/page.dart';
import '../remote/desktop/page.dart';
import '../remote/cli/page.dart';
import '../remote/logs/page.dart';
import '../infrared/categories_page.dart';
import '../key_dicts/key_dicts_page.dart';
import '../mifare/reader_key_wizard_page.dart';
import '../mifare/recover_page.dart';
import '../ulc/ulc_page.dart';
import '../subghz/seed/seed_page.dart';
import '../plotter/page.dart';
import 'models/tool.dart';
import 'widgets/app_version.dart';
import 'widgets/tool_item_badge.dart';
import 'widgets/tool_item_text.dart';
import '../../devices/device_scope.dart';
import '../../../services/connection/link_service.dart';

class ToolsPage extends StatelessWidget {
  const ToolsPage({super.key, this.pickDump});

  /// Where Classic for registration picks a saved dump from: the archive,
  /// which the shell owns (ADR 0006).
  final DumpPicker? pickDump;

  /// [localReady] is whether this computer can compile right now, which is
  /// what `ensureReady` enforces - not which backend the catalog is using.
  /// Flibler has no server path, so pinning the server or a catalog build
  /// faulting leaves it working; it used to take the entry point with it. #248
  static List<ToolGroup> _toolGroups(
    L10n s,
    bool localReady,
    DumpPicker? pickDump,
  ) => [
    ToolGroup(
      header: ToolCardHeader(
        iconAsset: 'assets/ic/device/flipper.svg',
        iconColor: const Color(0xFF589DFF),
        title: s.toolsGroupDeviceControl,
      ),
      items: [
        ToolItemModel(
          iconAsset: 'assets/ic/app/controller.svg',
          iconColor: const Color(0xFFFFFFFF),
          title: s.toolRemoteDesktop,
          description: s.toolRemoteDesktopSubtitle,
          routeBuilder: _buildRemoteControlPage,
        ),
        if (!Platform.isIOS)
          ToolItemModel(
            iconAsset: 'assets/ic/app/cli.svg',
            iconColor: const Color(0xFFFF9B34),
            title: s.toolCommandLine,
            description: s.toolCommandLineSubtitle,
            onTap: _openCliPage,
          ),
        // USB only, like the CLI it runs on.
        if (!Platform.isIOS)
          ToolItemModel(
            iconAsset: 'assets/ic/app/logs.svg',
            iconColor: const Color(0xFF8BC34A),
            title: s.toolDeviceLogs,
            description: s.toolDeviceLogsSubtitle,
            routeBuilder: _buildDeviceLogsPage,
          ),
        ToolItemModel(
          iconAsset: 'assets/ic/app/paint-large.svg',
          iconColor: const Color(0xFFE85858),
          title: s.toolPixelDraw,
          description: s.toolPixelDrawSubtitle,
          routeBuilder: _buildPaintPage,
        ),
      ],
    ),
    ToolGroup(
      header: ToolCardHeader(
        iconAsset: 'assets/ic/fileformat/nfc.svg',
        iconColor: ArchiveCategoryColor.nfc.color,
        title: s.toolsGroupNfc,
      ),
      items: [
        ToolItemModel(
          iconAsset: 'assets/ic/app/mifare-key.svg',
          iconColor: ArchiveCategoryColor.nfc.color,
          title: s.toolMifare,
          description: s.toolMifareSubtitle,
          routeBuilder: _buildRecoverPage,
        ),
        ToolItemModel(
          iconAsset: 'assets/ic/app/ulc-key.svg',
          iconColor: ArchiveCategoryColor.nfc.color,
          title: s.toolUlcRecovery,
          description: s.toolUlcRecoverySubtitle,
          routeBuilder: _buildUlcPage,
          badge: s.toolBadgeBeta,
        ),
        ToolItemModel(
          iconAsset: 'assets/ic/app/reader.svg',
          iconColor: ArchiveCategoryColor.nfc.color,
          title: s.toolReaderKeys,
          description: s.toolReaderKeysSubtitle,
          routeBuilder: (context) => ReaderKeyWizardPage(
            client: DeviceScope.clientOf(context),
            pickDump: pickDump,
          ),
          badge: s.toolBadgeBeta,
        ),
      ],
    ),
    if (AssemblerController.isSupported)
      ToolGroup(
        header: ToolCardHeader(
          iconAsset: 'assets/ic/app/apps.svg',
          iconColor: const Color(0xFF4DB6AC),
          title: s.toolsGroupApps,
        ),
        items: [
          ToolItemModel(
            iconAsset: 'assets/ic/fileformat/plugins.svg',
            iconColor: const Color(0xFF4DB6AC),
            title: 'Flibler',
            // Not ready is worth saying rather than hiding: the page links to
            // the assembler settings, and deploying the SDK brings it back.
            description: localReady
                ? s.toolFliblerSubtitle
                : s.toolFliblerNeedsSdk,
            onTap: _openFliblerPage,
            badge: s.toolBadgeBeta,
          ),
        ],
      ),
    ToolGroup(
      header: ToolCardHeader(
        iconAsset: 'assets/ic/app/files.svg',
        iconColor: const Color(0xFF8BC34A),
        title: s.toolsGroupFileUtils,
      ),
      items: [
        ToolItemModel(
          iconAsset: 'assets/ic/fileformat/sub.svg',
          iconColor: const Color(0xFFFF9B34),
          title: s.toolSeedRecovery,
          description: s.toolSeedRecoverySubtitle,
          routeBuilder: _buildSeedPage,
        ),
        ToolItemModel(
          iconAsset: 'assets/ic/action/lock.svg',
          iconColor: const Color(0xFF34C7A4),
          title: s.toolKeyDicts,
          description: s.toolKeyDictsSubtitle,
          routeBuilder: _buildKeyDictsPage,
          badge: s.toolBadgeBeta,
        ),
        ToolItemModel(
          iconAsset: 'assets/ic/fileformat/ir.svg',
          iconColor: const Color(0xFFAF52DE),
          title: s.toolRemotesLibrary,
          description: s.toolRemotesLibrarySubtitle,
          routeBuilder: _buildIrLibPage,
        ),
        ToolItemModel(
          iconAsset: 'assets/ic/app/sub-tools.svg',
          iconColor: const Color(0xFFFF9B34),
          title: s.toolPulsePlotter,
          description: s.toolPulsePlotterSubtitle,
          routeBuilder: _buildPlotterPage,
          badge: s.toolBadgeBeta,
        ),
        ToolItemModel(
          iconAsset: 'assets/ic/fileformat/sub.svg',
          iconColor: const Color(0xFF8BC34A),
          title: s.toolSavedLocations,
          description: s.toolSavedLocationsSubtitle,
          onTap: _openFlipperMapPage,
        ),
      ],
    ),
    ToolGroup(
      items: [
        ToolItemModel(
          iconAsset: 'assets/ic/fileformat/settings.svg',
          iconColor: const Color(0xFF9E9E9E),
          title: s.settingsTitle,
          description: s.toolSettingsSubtitle,
          onTap: _openSettingsPage,
        ),
      ],
    ),
    ToolGroup(
      items: [
        ToolItemModel(
          iconAsset: 'assets/ic/info/lg.svg',
          iconColor: const Color(0xFF589DFF),
          title: s.aboutTitle,
          description: s.toolAboutSubtitle,
          onTap: _openAboutPage,
        ),
      ],
    ),
  ];

  Widget _groupHeader(ToolCardHeader header, QAppColors colors) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
      child: Row(
        children: [
          QIcon(asset: header.iconAsset, color: header.iconColor, size: 24),
          const SizedBox(width: 12),
          Expanded(
            child: FitText.line(
              child: Text(
                header.title,
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 16,
                  height: 1.2,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _toolItem(BuildContext context, ToolItemModel item) {
    final colors = context.appColors;
    return Row(
      children: [
        QIconBadge(asset: item.iconAsset, color: item.iconColor),
        const SizedBox(width: 8),
        Expanded(
          child: ToolItemText(title: item.title, description: item.description),
        ),
        if (item.badge != null) ToolItemBadge(label: item.badge!),
        Padding(
          padding: const EdgeInsets.only(left: 8),
          child: QIcon(
            asset: 'assets/ic/nav/navigate-tool.svg',
            color: colors.textMuted,
            size: 16,
          ),
        ),
      ],
    );
  }

  /// One tool page at a time, whichever way the card opens one.
  ///
  /// Both branches, because every item here opens a page: the five that
  /// declare `onTap` push too - the CLI page directly, the rest through
  /// `openRoute` - and the first draft of this guard sat inside the
  /// `routeBuilder` branch only, under a comment claiming it covered the card
  /// list. It covered six of eleven cards, and the five it missed included the
  /// worst one: `CliPage.initState` kicks `_bootstrap()` behind a per-instance
  /// `_busy`, so two of them open two CLI channels on one Flipper.
  ///
  /// The worst payload among the rest is Recover, which builds its own
  /// controller in `initState` and calls `start()` - `_running` is per
  /// instance, so it guards nothing across two stacked pages. Both load the
  /// user's key dictionary and both write it back, so one run's recovered keys
  /// are lost. #244.
  VoidCallback? _resolveTap(BuildContext context, ToolItemModel item) {
    final routeBuilder = item.routeBuilder;
    final open =
        item.onTap ??
        (routeBuilder == null
            ? null
            : (BuildContext c) => pushPage(c, routeBuilder));
    if (open == null) return null;
    // One guard over both kinds of item, so the mistake the comment above
    // describes cannot be made again by adding a branch.
    return () {
      if (!isTopRoute(context)) return;
      open(context);
    };
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return ColoredBox(
      color: colors.background,
      child: SafeArea(
        left: false,
        right: false,
        bottom: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(top: 9, bottom: 14),
          child: AnimatedBuilder(
            animation: AssemblerController.instance,
            builder: (context, _) => Column(
              children: [
                for (final group in _toolGroups(
                  context.l10n,
                  AssemblerController.instance.localReady,
                  pickDump,
                ))
                  if (group.items.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: GroupedCardList<ToolItemModel>(
                        header: group.header == null
                            ? null
                            : _groupHeader(group.header!, colors),
                        items: group.items,
                        onTap: (item) => _resolveTap(context, item),
                        itemBuilder: _toolItem,
                      ),
                    ),
                const AppVersionLabel(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Widget _buildRecoverPage(BuildContext context) =>
    RecoverPage(client: DeviceScope.clientOf(context));

Widget _buildUlcPage(BuildContext context) =>
    UlcPage(client: DeviceScope.clientOf(context));

Widget _buildSeedPage(BuildContext context) =>
    SeedPage(client: DeviceScope.clientOf(context));

Widget _buildKeyDictsPage(BuildContext context) =>
    KeyDictsPage(client: DeviceScope.clientOf(context));

Widget _buildPlotterPage(BuildContext context) => const PulsePlotterPage();

Future<void> _openFlipperMapPage(BuildContext context) async {
  await openRoute(context, AppRoute.archiveMap);
}

Widget _buildIrLibPage(BuildContext context) => const IrCategoriesPage();

Future<void> _openAboutPage(BuildContext context) async {
  await openRoute(context, AppRoute.about);
}

Future<void> _openSettingsPage(BuildContext context) async {
  await openRoute(context, AppRoute.appSettings);
}

Widget _buildPaintPage(BuildContext context) =>
    ProjectManagerPage(client: DeviceScope.clientOf(context));

Future<void> _openFliblerPage(BuildContext context) async {
  await openRoute(context, AppRoute.fliblerProject);
}

Widget _buildRemoteControlPage(BuildContext context) =>
    RemoteControlPage(client: DeviceScope.clientOf(context));

Widget _buildDeviceLogsPage(BuildContext context) => DeviceLogsPage(
  client: DeviceScope.clientOf(context),
  links: LinkService.instance,
);

Future<void> _openCliPage(BuildContext context) async {
  final client = DeviceScope.clientOf(context);
  await Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => CliPage(client: client, links: LinkService.instance),
    ),
  );
}
