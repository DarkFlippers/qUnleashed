import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../services/localization/l10n.dart';
import '../../../../theme/theme.dart';
import '../../../../components/notification.dart';
import '../../../../components/progress_button.dart';
import '../../actions.dart';
import 'install_failure.dart';
import '../../data/catalog_api.dart' show CatalogFamily;
import '../../data/catalog_state.dart';
import '../../data/install_engine.dart';
import '../../data/models/card.dart';
import '../../data/models/category.dart';
import '../../data/models/detail.dart';
import '../../../../services/logging.dart';

class AppActionButton extends StatelessWidget {
  const AppActionButton({
    super.key,
    required this.engine,
    required this.state,
    required this.app,
    this.category,
    this.detail,
    this.size = AppActionButtonSize.compact,
    this.family = CatalogFamily.apps,
  });

  final InstallEngine engine;
  final CatalogAppState state;
  final AppCard app;
  final AppCategory? category;
  final AppDetail? detail;
  final AppActionButtonSize size;
  final CatalogFamily family;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final action = engine.actionFor(app);

    if (action != null) {
      return _ActionRow(
        size: size,
        primary: _buildProgressButton(
          type: action.type,
          stage: action.stage,
          progress: action.progress,
          cancelling: engine.isCancelling(app.alias),
        ),
      );
    }

    final face = _face(context, colors);
    return _ActionRow(
      size: size,
      primary: _buildButton(
        label: face.label,
        color: face.color,
        onTap: face.onTap,
      ),
      secondary: face.secondary,
    );
  }

  /// What the button says and does when nothing is running for the app.
  _ActionFace _face(BuildContext context, QAppColors colors) {
    Widget delete() => _SquareButton(
      dimension: size == AppActionButtonSize.large ? 46 : 34,
      radius: size == AppActionButtonSize.large ? 10 : 8,
      icon: Icons.delete_outline,
      iconColor: colors.danger,
      iconSize: size == AppActionButtonSize.large ? 22 : 18,
      onTap: () => _confirmDelete(context),
    );

    if (family == CatalogFamily.animations) {
      final installed = engine.isReady && state != CatalogAppState.install;
      return (
        label: !engine.isReady
            ? l10n.appActionDownload
            : installed
            ? l10n.appActionUpdate
            : l10n.appActionInstall,
        color: installed ? colors.success : colors.accent,
        onTap: () => _installAnimation(context),
        secondary: null,
      );
    }

    if (!engine.isReady) {
      final api = _downloadApi;
      return (
        label: l10n.appActionInstall,
        color: colors.accent,
        onTap: () => _connectHint(context),
        secondary: api == null
            ? null
            : _SquareButton(
                dimension: 48,
                radius: 10,
                icon: Icons.download,
                iconColor: colors.textPrimary,
                iconSize: 22,
                tooltip: context.l10n.appActionDownload,
                onTap: () => _download(context, api),
              ),
      );
    }

    if (family == CatalogFamily.menuStyles) {
      return switch (state) {
        CatalogAppState.install => (
          label: l10n.appActionInstall,
          color: colors.accent,
          onTap: () => _installMenuStyle(context),
          secondary: null,
        ),
        CatalogAppState.update => (
          label: l10n.appActionUpdate,
          color: colors.success,
          onTap: () => _installMenuStyle(context),
          secondary: null,
        ),
        CatalogAppState.open => (
          label: l10n.appActionInstalled,
          color: colors.textMuted,
          onTap: null,
          secondary: null,
        ),
      };
    }

    return switch (state) {
      CatalogAppState.install => (
        label: l10n.appActionInstall,
        color: colors.accent,
        onTap: () => _install(context),
        secondary: null,
      ),
      CatalogAppState.update => (
        label: l10n.appActionUpdate,
        color: colors.success,
        onTap: () => _install(context),
        secondary: delete(),
      ),
      // A terminal command has nothing to open: it runs from the CLI.
      CatalogAppState.open when family == CatalogFamily.cli => (
        label: l10n.appActionInstalled,
        color: colors.textMuted,
        onTap: null,
        secondary: delete(),
      ),
      CatalogAppState.open => (
        label: l10n.appActionOpen,
        color: colors.accent,
        onTap: () => _launchApp(context),
        secondary: delete(),
      ),
    };
  }

  Widget _buildProgressButton({
    required AppActionType type,
    required AppActionStage stage,
    required double progress,
    required bool cancelling,
  }) {
    final progressState = _ProgressState.resolve(type, stage, cancelling);
    final isLarge = size == AppActionButtonSize.large;
    final indeterminate = progressState.indeterminate;
    return ProgressButton(
      text: progressState.label,
      color: progressState.color,
      onPressed: cancelling ? null : () => engine.cancel(app.alias),
      progress: indeterminate ? null : progress,
      indeterminate: indeterminate,
      showPercent: !indeterminate,
      height: isLarge ? 48 : 32,
      borderRadius: isLarge ? 10 : 8,
      horizontalPadding: isLarge ? 12 : 8,
      textStyle: ProgressButton.defaultTextStyle.copyWith(
        fontSize: isLarge ? 40 : 20,
      ),
    );
  }

  Widget _buildButton({
    required String label,
    required Color color,
    VoidCallback? onTap,
  }) {
    final isLarge = size == AppActionButtonSize.large;
    return ProgressButton(
      text: label,
      color: color,
      onPressed: onTap,
      height: isLarge ? 48 : 32,
      borderRadius: isLarge ? 10 : 8,
      horizontalPadding: isLarge ? 24 : 12,
      textStyle: ProgressButton.defaultTextStyle.copyWith(
        fontSize: isLarge ? 40 : 20,
      ),
    );
  }

  /// The api of the build a download would fetch: on an app's own page, for
  /// a family that is built, when one is ready. Null hides the button.
  String? get _downloadApi {
    if (size != AppActionButtonSize.large) return null;
    if (family == CatalogFamily.animations) return null;
    final version = detail?.card.currentVersion ?? app.currentVersion;
    if (version == null || version.id.isEmpty) return null;
    final api = version.currentBuild?.sdk?.api ?? '';
    return api.isEmpty ? null : api;
  }

  /// Saves the build to this phone or computer, for a Flipper that is not
  /// here: the server names the file, the browser keeps it.
  Future<void> _download(BuildContext context, String api) async {
    final version = detail?.card.currentVersion ?? app.currentVersion;
    final uri = engine.api.buildDownloadUri(
      version!.id,
      api: api,
      target: engine.api.target ?? 'f7',
      family: family,
    );
    var started = false;
    try {
      started = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (e) {
      LogService.warn('[AppAction] download of ${app.alias} failed: $e');
    }
    if (started || !context.mounted) return;
    context.showNotification(
      context.l10n.appDownloadFailed,
      type: QNotificationType.warning,
    );
  }

  void _connectHint(BuildContext context) {
    context.showNotification(
      context.l10n.catalogConnectToInstall,
      type: QNotificationType.warning,
    );
  }

  Future<void> _installMenuStyle(BuildContext context) async {
    final ok = await engine.installMenuStyle(app);
    if (!context.mounted) return;
    if (!ok) {
      _reportFailure(context);
      return;
    }
    context.showNotification(
      context.l10n.menuStyleInstalledHint,
      type: QNotificationType.good,
      duration: const Duration(seconds: 6),
    );
  }

  Future<void> _install(BuildContext context) async {
    final ok = await engine.installOrUpdate(
      app,
      category: category,
      detail: detail,
    );
    if (!context.mounted) return;
    if (!ok) {
      _reportFailure(context);
    } else if (family == CatalogFamily.cli) {
      context.showNotification(
        context.l10n.cliInstalledHint,
        type: QNotificationType.good,
        duration: const Duration(seconds: 6),
      );
    }
  }

  Future<void> _installAnimation(BuildContext context) async {
    final toLibrary = !engine.isReady;
    final ok = await engine.installAnimation(app);
    if (!context.mounted) return;
    if (!ok) {
      _reportFailure(context);
      return;
    }
    if (toLibrary) {
      context.showNotification(
        context.l10n.paintSaved(app.name),
        type: QNotificationType.good,
      );
    }
  }

  void _reportFailure(BuildContext context) {
    // None when the install was cancelled: that is not a failure.
    final failure = engine.takeFailure(app.alias);
    if (failure == null) return;
    context.showNotification(
      installFailureText(context.l10n, failure),
      type: QNotificationType.error,
      duration: const Duration(seconds: 6),
    );
  }

  Future<void> _launchApp(BuildContext context) => launchApp(
    context,
    () => engine.launch(app, category: category),
    // The *path*, resolved the way the engine resolves it, because the app
    // manager and the installer key on a path too: keyed on the alias here,
    // the same app launched from the catalog and from the manager passed both
    // guards and still gave two screen streams. The alias is the fallback for
    // an app with no installed manifest, which cannot be launched anyway.
    target: engine.manifests.byAlias(app.alias)?.path ?? app.alias,
  );

  Future<void> _confirmDelete(BuildContext context) =>
      confirmDeleteApp(context, engine: engine, app: app, category: category);
}

enum AppActionButtonSize { compact, large }

typedef _ActionFace = ({
  String label,
  Color color,
  VoidCallback? onTap,
  Widget? secondary,
});

class _ActionRow extends StatelessWidget {
  const _ActionRow({required this.size, required this.primary, this.secondary});

  final AppActionButtonSize size;
  final Widget primary;
  final Widget? secondary;

  @override
  Widget build(BuildContext context) {
    final isLarge = size == AppActionButtonSize.large;
    if (secondary == null) {
      if (isLarge) return primary;
      return SizedBox(width: 92, child: primary);
    }
    return Row(
      mainAxisSize: isLarge ? MainAxisSize.max : MainAxisSize.min,
      children: [
        if (isLarge)
          Expanded(child: primary)
        else
          SizedBox(width: 92, child: primary),
        SizedBox(width: isLarge ? 12 : 8),
        secondary!,
      ],
    );
  }
}

/// A square beside the main button: the icon alone, its name in the tooltip
/// for whoever cannot see it when it has one.
class _SquareButton extends StatelessWidget {
  const _SquareButton({
    required this.dimension,
    required this.radius,
    required this.icon,
    required this.iconColor,
    required this.iconSize,
    required this.onTap,
    this.tooltip,
  });

  final double dimension;
  final double radius;
  final IconData icon;
  final Color iconColor;
  final double iconSize;
  final VoidCallback onTap;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final radius = BorderRadius.circular(this.radius);
    final button = Material(
      color: Colors.transparent,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: colors.divider, width: 1.25),
        borderRadius: radius,
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: radius,
        child: SizedBox(
          width: dimension,
          height: dimension,
          child: Icon(icon, color: iconColor, size: iconSize),
        ),
      ),
    );
    final tooltip = this.tooltip;
    return tooltip == null ? button : Tooltip(message: tooltip, child: button);
  }
}

class _ProgressState {
  const _ProgressState({
    required this.label,
    required this.color,
    this.indeterminate = true,
  });

  final String label;
  final Color color;

  /// No measurable progress: every stage but a transfer.
  final bool indeterminate;

  static _ProgressState resolve(
    AppActionType type,
    AppActionStage stage,
    bool cancelling,
  ) {
    final color = switch (type) {
      AppActionType.update => FlipperOriginalColors.green,
      AppActionType.delete => FlipperOriginalColors.danger,
      AppActionType.install => FlipperOriginalColors.accent,
    };
    if (cancelling) {
      return _ProgressState(label: l10n.appActionCancel, color: color);
    }
    if (stage == AppActionStage.queued) {
      return _ProgressState(label: l10n.appActionQueued, color: color);
    }
    if (stage == AppActionStage.check) {
      return _ProgressState(label: l10n.appActionCheck, color: color);
    }
    if (stage == AppActionStage.build) {
      return _ProgressState(label: l10n.appActionBuild, color: color);
    }
    if (type == AppActionType.delete) {
      return _ProgressState(label: l10n.appActionDelete, color: color);
    }
    return _ProgressState(
      label: stage == AppActionStage.upload
          ? l10n.appActionUpload
          : l10n.appActionDownload,
      color: color,
      indeterminate: false,
    );
  }
}
