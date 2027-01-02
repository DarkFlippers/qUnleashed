import 'package:flutter/material.dart';

import '../../../components/fit_text.dart';
import '../../../services/guarded.dart';
import '../../../services/localization/l10n.dart';
import '../../../components/icon.dart';
import 'widgets/mode_badge.dart';
import 'widgets/states.dart';
import '../../../components/navigation.dart';
import '../../../theme/theme.dart';
import '../../../services/assembler/controller.dart';
import '../../../components/notification.dart';
import '../data/apps_backend.dart';
import '../manager/install_page.dart';
import '../manager/page.dart';
import 'detail_page.dart';
import 'controller.dart';
import '../data/models/card.dart';
import 'widgets/card.dart';
import 'widgets/categories_filter.dart';
import 'widgets/action_button.dart';
import 'widgets/sort_dropdown.dart';
import 'widgets/submit_dialog.dart';

class AppsCatalogPage extends StatefulWidget {
  const AppsCatalogPage({super.key});

  @override
  State<AppsCatalogPage> createState() => _AppsCatalogPageState();
}

enum AppsView { catalog, manager, plugins }

class _AppsCatalogPageState extends State<AppsCatalogPage>
    with SingleTickerProviderStateMixin {
  AppsView _view = AppsView.catalog;

  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
    value: 1,
  );

  void _show(AppsView view) {
    if (_view == view) return;
    setState(() => _view = view);
    _fade
      ..value = 0
      ..forward();
  }

  @override
  void dispose() {
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<CatalogMode>(
      valueListenable: AppsBackend.instance.mode,
      builder: (context, mode, _) {
        final hasCatalog = AppsCatalogController.showsCatalog(mode);
        return Stack(
          children: [
            IndexedStack(
              index: _view.index,
              sizing: StackFit.expand,
              children: [
                CatalogView(
                  active: _view == AppsView.catalog,
                  onOpenManager: () => _show(AppsView.manager),
                ),
                AppsManagerPage(
                  onOpenCatalog: hasCatalog
                      ? () => _show(AppsView.catalog)
                      : null,
                  onOpenPlugins: () => _show(AppsView.plugins),
                ),
                AtpInstallPage(
                  onOpenCatalog: hasCatalog
                      ? () => _show(AppsView.catalog)
                      : null,
                  onOpenManager: () => _show(AppsView.manager),
                ),
              ],
            ),
            IgnorePointer(
              child: FadeTransition(
                opacity: Tween<double>(begin: 1, end: 0).animate(
                  CurvedAnimation(parent: _fade, curve: Curves.easeOut),
                ),
                child: ColoredBox(
                  color: context.appColors.background,
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class CatalogView extends StatefulWidget {
  const CatalogView({
    super.key,
    this.onOpenManager,
    this.active = true,
    this.controller,
  });

  /// The view's own from here on, which disposes it. Null builds the app's.
  final AppsCatalogController? controller;
  final VoidCallback? onOpenManager;
  final bool active;

  @override
  State<CatalogView> createState() => _CatalogViewState();
}

class _CatalogViewState extends State<CatalogView> {
  late final AppsCatalogController _ctrl =
      widget.controller ?? AppsCatalogController();
  final ScrollController _scroll = ScrollController();
  final TextEditingController _searchCtrl = TextEditingController();
  bool _searchOpen = false;
  bool _managerHandoff = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _ctrl.initialize();
    });
  }

  bool get _nearEnd =>
      _scroll.hasClients && _scroll.position.extentAfter <= 500;

  void _onScroll() {
    if (_nearEnd) _ctrl.loadMore();
  }

  /// A turn to two columns halves the list, and can leave it at its end with no
  /// scroll to say so. A list with no apps is left to [_onScroll]: the first
  /// page is the controller's to ask for, and a drag asks again if it failed.
  bool _onMetrics(ScrollMetricsNotification notification) {
    if (notification.depth == 0 && _nearEnd && _ctrl.apps.isNotEmpty) {
      _ctrl.loadMore();
    }
    return false;
  }

  void _openAssembler() {
    openRoute(context, AppRoute.assemblerConsole);
  }

  // The detail page fetches the app in initState, so a second tap is a second
  // request as well as a second page. Found by the push-site census rather
  // than by the audit in #244, which did not reach this file.
  void _openApp(AppCard app) {
    pushPage(
      context,
      (_) => AppDetailPage(
        alias: app.alias,
        controller: _ctrl,
        knownCategory: _ctrl.categoryFor(app),
      ),
    );
  }

  @override
  void dispose() {
    _scroll.dispose();
    _searchCtrl.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, _) {
        _syncMode();
        return Scaffold(
          backgroundColor: colors.background,
          body: SafeArea(child: _buildForMode(context)),
          floatingActionButton: _showsBuilder
              ? FloatingActionButton(
                  backgroundColor: colors.accent,
                  foregroundColor: colors.onAccent,
                  tooltip: context.l10n.catalogAssemblerTooltip,
                  onPressed: _openAssembler,
                  child: QIcon(
                    asset: 'assets/ic/fileformat/settings.svg',
                    color: colors.onAccent,
                    size: 24,
                  ),
                )
              : null,
        );
      },
    );
  }

  bool get _showsCatalog =>
      AppsCatalogController.showsCatalog(_ctrl.mode.value);

  /// The assembler console only has something to show while the catalog builds
  /// apps from source, so the button follows the mode, not the platform alone.
  bool get _showsBuilder =>
      _ctrl.mode.value == CatalogMode.sourceBuild &&
      AssemblerController.isSupported;

  void _syncMode() {
    if (_ctrl.mode.value != CatalogMode.managerOnly) {
      _managerHandoff = false;
      return;
    }
    if (_managerHandoff) return;
    _managerHandoff = true;
    // A catalogue that could not be reached resolves to manager-only, which
    // on screen is indistinguishable from a firmware the catalogue does not
    // serve - so the user was told their Flipper was the problem when the
    // network was. The flag has existed all along and only Settings -> Apps
    // read it. #112.
    final offline = AppsBackend.instance.catalogOffline;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (offline && mounted) {
        context.showNotification(
          context.l10n.appsCatalogUnreachable,
          type: QNotificationType.warning,
        );
      }
      widget.onOpenManager?.call();
    });
  }

  Widget _buildForMode(BuildContext context) {
    if (_showsCatalog) return _buildCatalog(context);
    if (_ctrl.mode.value == CatalogMode.resolving) {
      return Center(
        child: CircularProgressIndicator(color: context.appColors.accent),
      );
    }
    return const SizedBox.shrink();
  }

  Widget _buildCatalog(BuildContext context) {
    final colors = context.appColors;
    return RefreshIndicator(
      color: colors.accent,
      // This one already returned its work; what it did not have is a
      // handler. `RefreshIndicator` does not catch a rejected `onRefresh`, so
      // a failed category load reached the zone as `[uncaught]`. #23
      onRefresh: () => guarded('[AppsCatalog] pull to refresh', () async {
        await _ctrl.loadCategories();
        await _ctrl.refresh();
      }),
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: _onMetrics,
        child: CustomScrollView(
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverToBoxAdapter(child: _buildHeader(context)),
            if (_ctrl.categoriesLoading && _ctrl.categories.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: CircularProgressIndicator(color: colors.accent),
                ),
              )
            else
              _buildAppsGrid(context),
            SliverToBoxAdapter(child: _buildFooter(context)),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final colors = context.appColors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              // The title group takes the room the buttons leave, and the
              // title itself gives way first: a translated catalogTitle is
              // half again as long as the English one and overflowed the row
              // by 140px at 310px wide.
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: FitText.line(
                        child: Text(
                          context.l10n.catalogTitle,
                          style: TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.w800,
                            color: colors.textPrimary,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    CatalogModeBadge(
                      mode: _ctrl.mode.value,
                      deviceApi: _ctrl.deviceApi,
                      catalogApi: _ctrl.compatApi ?? _ctrl.serverApi,
                    ),
                  ],
                ),
              ),
              IconButton(
                icon: Icon(Icons.manage_search, color: colors.textPrimary),
                tooltip: context.l10n.catalogManageTooltip,
                onPressed: widget.onOpenManager,
              ),
              IconButton(
                icon: Icon(Icons.add_circle_outline, color: colors.textPrimary),
                tooltip: context.l10n.catalogSubmitTooltip,
                onPressed: () => SubmitAppDialog.show(context),
              ),
              IconButton(
                icon: Icon(
                  _searchOpen ? Icons.close : Icons.search,
                  color: colors.textPrimary,
                ),
                onPressed: () {
                  setState(() {
                    _searchOpen = !_searchOpen;
                    if (!_searchOpen) {
                      _searchCtrl.clear();
                      _ctrl.setQuery('');
                    }
                  });
                },
              ),
            ],
          ),
          if (_searchOpen) ...[
            const SizedBox(height: 4),
            TextField(
              controller: _searchCtrl,
              autofocus: true,
              onChanged: _ctrl.setQuery,
              decoration: InputDecoration(
                hintText: context.l10n.catalogSearchHint,
                prefixIcon: Icon(Icons.search, color: colors.textMuted),
                filled: true,
                fillColor: colors.card,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 0,
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          CategoriesFilter(
            categories: _ctrl.categories,
            current: _ctrl.currentCategory,
            onSelect: _ctrl.selectCategory,
          ),
          const SizedBox(height: 12),
          SortDropdown(value: _ctrl.sort, onChanged: _ctrl.selectSort),
          const SizedBox(height: 16),
        ],
      ),
    );
  }

  Widget _buildAppsGrid(BuildContext context) {
    final colors = context.appColors;
    final apps = _ctrl.apps;

    if (apps.isEmpty) {
      if (_ctrl.appsLoading) {
        return SliverFillRemaining(
          hasScrollBody: false,
          child: Center(child: CircularProgressIndicator(color: colors.accent)),
        );
      }
      return SliverFillRemaining(
        hasScrollBody: false,
        child: CatalogEmptyView(failed: _ctrl.lastError != null),
      );
    }

    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      sliver: SliverLayoutBuilder(
        builder: (context, constraints) {
          const cardWidth = 360.0;
          final cross = (constraints.crossAxisExtent / cardWidth).floor().clamp(
            1,
            6,
          );
          return SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: cross,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              mainAxisExtent: 220,
            ),
            delegate: SliverChildBuilderDelegate((context, index) {
              final app = apps[index];
              final cat = _ctrl.categoryFor(app);
              return AppCardView(
                app: app,
                category: cat,
                onTap: () => _openApp(app),
                action: AppActionButton(
                  engine: _ctrl.engine,
                  state: _ctrl.stateFor(app),
                  app: app,
                  category: cat,
                ),
              );
            }, childCount: apps.length),
          );
        },
      ),
    );
  }

  Widget _buildFooter(BuildContext context) {
    final colors = context.appColors;
    if (_ctrl.appsLoading && _ctrl.apps.isNotEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 18),
        child: Center(child: CircularProgressIndicator(color: colors.accent)),
      );
    }
    if (_ctrl.reachedEnd && _ctrl.apps.isNotEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 18),
        child: Center(
          child: Text(
            context.l10n.catalogEnd,
            style: TextStyle(color: colors.textMuted, fontSize: 12),
          ),
        ),
      );
    }
    return const SizedBox(height: 16);
  }
}
