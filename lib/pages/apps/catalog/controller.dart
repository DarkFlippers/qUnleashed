import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../../../services/guarded.dart';
import '../../../services/assembler/controller.dart';
import '../data/animation_files.dart';
import '../data/apps_backend.dart';
import '../data/catalog_api.dart';
import '../data/catalog_mode.dart';
import '../data/categories.dart';
import '../data/catalog_state.dart';
import '../data/catalog_feed.dart';
import '../data/install_engine.dart';
import '../data/manifest_registry.dart';
import '../data/models/author.dart';
import '../data/models/card.dart';
import '../data/models/category.dart';
import '../icons/icon_resolver.dart';

export '../data/catalog_mode.dart' show CatalogMode;
export '../data/catalog_state.dart' show CatalogAppState;
export '../data/install_engine.dart'
    show AppAction, AppActionType, AppActionStage;

enum CatalogSearchView { everything, authors }

/// Where one of the catalog's loads stands: the feed, or the categories.
///
/// One value rather than the loading flag and error each of them had. That
/// pair could say "loading" and "failed" at once - a retry in flight over an
/// earlier failure - and left every reader to pick which wins; and the one
/// error the page read put the feed's ahead of the categories', whatever had
/// happened since. The controller resolves it as it goes: a load in flight
/// is [isLoading] whatever came before it, and only a load that settled on a
/// failure carries an [error]. `FirmwareFetchState` in
/// `devices/firmware/directory.dart` is the same idea for a firmware
/// directory.
@immutable
class CatalogLoadState {
  /// Nothing in flight, and the last load, if there was one, did not fail.
  const CatalogLoadState.done() : isLoading = false, error = null;

  /// A load is in flight.
  const CatalogLoadState.loading() : isLoading = true, error = null;

  /// The last load failed with [error], and nothing is in flight.
  const CatalogLoadState.failed(Object this.error) : isLoading = false;

  final bool isLoading;

  /// Why the last load failed; null unless it did.
  final Object? error;

  bool get hasFailed => error != null;
}

class AppsCatalogController extends ChangeNotifier {
  AppsCatalogController({
    this.pageSize = 48,
    this.authorId,
    this._family = CatalogFamily.apps,
  }) {
    _endpoint = api.endpoint;
    _backend.mode.addListener(_onModeChanged);
  }

  final AppsBackend _backend = AppsBackend.instance;

  /// What an install changes, apart from the list: the apps, animations and
  /// menu styles on the device, the install engine's queue and progress, and
  /// the builder - switching between the local and the server one changes
  /// what the install buttons do.
  ///
  /// The controller's own listeners do not hear these. They are the whole
  /// page, and the engine reports progress about seven times a second, so a
  /// page that rebuilt on each step rebuilt its bar, tabs, chips and grid
  /// for one button. A widget that shows install state listens here instead,
  /// as well as to the controller when it also reads the list or the mode.
  Listenable get installState => _installState;
  late final Listenable _installState = Listenable.merge([
    _backend.manifests,
    _backend.engine,
    _backend.dolphin,
    _backend.styleManifests,
    AssemblerController.instance,
  ]);
  final int pageSize;
  final String? authorId;

  AppsCatalogApi get api => _backend.api;
  InstallEngine get engine => _backend.engine;
  ManifestRegistry get manifests => _backend.manifests;
  AnimationFiles get animationFiles => _backend.animationFiles;

  late CatalogFeed _catalogFeed = CatalogFeed(api);
  int _generation = 0;
  bool _disposed = false;
  String? _endpoint;
  int _categoryGeneration = 0;
  Future<void>? _inFlight;

  final List<AppCard> _catalogCards = [];
  final Set<String> _catalogAliases = {};

  List<AppCategory> _categories = const [];
  List<AppCategory> get categories => _categories;

  AppCategory? _currentCategory;
  AppCategory? get currentCategory => _currentCategory;

  AppsSort _sort = AppsSort.newUpdates;

  /// The order asked for, and the one shown. One the catalog cannot sort by
  /// - name or popularity, picked or kept from before, on v0 - is the
  /// default there: no request carries one.
  AppsSort get sort => api.sorts.contains(_sort) ? _sort : AppsSort.newUpdates;

  CatalogFamily _family;
  CatalogFamily get family => _family;

  CatalogFamily familyOf(AppCard app) =>
      CatalogFamily.byServerName(app.family) ?? _family;

  CatalogSearchView? _searchView;
  CatalogSearchView? get searchView => _searchView;

  CatalogSearch? _search;
  CatalogSearch? get searchResult => _search;

  final List<AuthorSummary> _authors = [];
  late final List<AuthorSummary> _authorsView = UnmodifiableListView(_authors);

  /// A read-only view of the list as it is now, not a copy: it follows
  /// every later change. A caller that keeps it past the next notification
  /// takes its own copy.
  List<AuthorSummary> get authors => _authorsView;

  String _query = '';
  String get query => _query;

  static const Duration _queryDelay = Duration(milliseconds: 300);
  Timer? _queryDebounce;

  late final List<AppCard> _appsView = UnmodifiableListView(_catalogCards);

  /// In the order the server sent: it sorts, the app does not.
  ///
  /// A read-only view, not a copy, the same way as [authors].
  List<AppCard> get apps => _appsView;

  CatalogLoadState _categoriesState = const CatalogLoadState.done();
  CatalogLoadState get categoriesState => _categoriesState;

  /// Categories are on their way and there are none to show meanwhile.
  bool get awaitingCategories =>
      _categoriesState.isLoading && _categories.isEmpty;

  CatalogLoadState _feedState = const CatalogLoadState.done();

  /// The list of the current view: the feed, the authors or the search.
  CatalogLoadState get feedState => _feedState;

  bool _reachedEnd = false;
  bool get reachedEnd => _reachedEnd;

  /// The feed's failure ahead of the categories'. A load in flight carries
  /// none, so the categories' shows while the feed retries or once it is
  /// fine again.
  Object? get lastError => _feedState.error ?? _categoriesState.error;

  CatalogAppState stateFor(AppCard app) {
    final family = familyOf(app);
    if (family == CatalogFamily.animations) {
      return _backend.dolphin.contains(app.alias)
          ? CatalogAppState.update
          : CatalogAppState.install;
    }
    final registry = family == CatalogFamily.menuStyles
        ? _backend.styleManifests
        : manifests;
    // Variants of one item share its uid; a card made for one of them asks
    // about that app's own file.
    return catalogAppState(
      card: app,
      manifest: app.id.isNotEmpty && app.selectedAppId == null
          ? registry.byUid(app.id)
          : registry.byAlias(app.alias),
      targetSdk: _backend.targetSdk,
      ignoreSdkMismatch: _backend.ignoreSdkMismatch,
    );
  }

  ValueListenable<CatalogMode> get mode => _backend.mode;

  // Keep the console accessible when source builds were explicitly selected,
  // including before a device is connected or a build server is reachable.
  bool get showsBuilder =>
      _backend.preference == CatalogModePreference.sourceBuild ||
      _backend.mode.value == CatalogMode.sourceBuild;
  String? get deviceApi => _backend.deviceApi;
  String? get serverApi => _backend.serverApi;
  String? get compatApi => _backend.compatApi;

  AppCategory? categoryById(String id) {
    for (final c in _categories) {
      if (c.id == id) return c;
    }
    return null;
  }

  AppCategory? categoryFor(AppCard app) => categoryById(app.categoryId);

  Future<void> initialize() async {
    unawaited(
      guarded('[AppsCatalog] refresh manifests', manifests.ensureFresh),
    );
    _watchFamily(_family);
    await _backend.resolveMode();
    await _maybeLoad();
  }

  static bool showsCatalog(CatalogMode mode) =>
      mode == CatalogMode.normal ||
      mode == CatalogMode.nearestApi ||
      mode == CatalogMode.sourceBuild;

  Future<void> _maybeLoad() async {
    if (_disposed || !showsCatalog(_backend.mode.value)) return;
    if (_categories.isEmpty) await loadCategories();
    if (_catalogCards.isEmpty) await refresh();
  }

  void _onModeChanged() {
    if (_disposed) return;
    if (!showsCatalog(_backend.mode.value)) {
      _generation++;
      _categoryGeneration++;
      return;
    }
    if (_endpoint != api.endpoint) {
      _endpoint = api.endpoint;
      _categories = const [];
      _currentCategory = null;
      _searchView = null;
      _family = CatalogFamily.apps;
      _sort = AppsSort.newUpdates;
      CategoryRegistry.instance.useEndpoint(api.endpoint);
    }
    unawaited(guarded('[AppsCatalog] refresh on mode change', refresh));
    if (showsCatalog(_backend.mode.value)) {
      unawaited(guarded('[AppsCatalog] load on mode change', _maybeLoad));
    }
  }

  Future<void> loadCategories() async {
    final generation = ++_categoryGeneration;
    final endpoint = api.endpoint;
    final family = _family;
    bool stale() =>
        _disposed ||
        generation != _categoryGeneration ||
        family != _family ||
        endpoint != api.endpoint;
    _categoriesState = const CatalogLoadState.loading();
    if (family == CatalogFamily.apps) {
      CategoryRegistry.instance.useEndpoint(api.endpoint);
      final bundled = await CategoryRegistry.instance.ensureBundled();
      if (stale()) return;
      _categories = bundled;
    }
    notifyListeners();
    try {
      final fetched = family == CatalogFamily.apps
          ? await CategoryRegistry.instance.refreshFromCatalog(api)
          : nestCategories(
              await CategoryRegistry.instance.withBundledIcons(
                await api.fetchCategories(family: family),
              ),
            );
      if (stale()) return;
      _categories = fetched;
      _categoriesState = const CatalogLoadState.done();
    } catch (e) {
      if (stale()) return;
      _categoriesState = CatalogLoadState.failed(e);
    } finally {
      if (!stale()) notifyListeners();
    }
  }

  void selectCategory(AppCategory? category) {
    if (_currentCategory?.id == category?.id) return;
    _currentCategory = category;
    refresh();
  }

  Future<void> selectFamily(CatalogFamily family) async {
    final leavesSearchView = _searchView != null;
    _searchView = null;
    if (_family == family) {
      if (leavesSearchView) await refresh();
      return;
    }
    _family = family;
    _currentCategory = null;
    _categories = const [];
    if (_categoriesState.hasFailed) {
      _categoriesState = const CatalogLoadState.done();
    }
    _watchFamily(family);
    unawaited(guarded('[AppsCatalog] load categories', loadCategories));
    await refresh();
  }

  void selectSearchView(CatalogSearchView view) {
    if (_searchView == view) return;
    _searchView = view;
    if (view == CatalogSearchView.everything) {
      _watchFamily(CatalogFamily.animations);
      _watchFamily(CatalogFamily.menuStyles);
    }
    refresh();
  }

  void closeSearch() {
    _queryDebounce?.cancel();
    if (_query.isEmpty) return;
    _query = '';
    refresh();
  }

  void _watchFamily(CatalogFamily family) {
    if (family == CatalogFamily.animations) {
      unawaited(
        guarded(
          '[AppsCatalog] read animation manifest',
          _backend.dolphin.ensureFresh,
        ),
      );
    }
    if (family == CatalogFamily.menuStyles) {
      unawaited(
        guarded(
          '[AppsCatalog] read menu style manifests',
          _backend.watchMenuStyles,
        ),
      );
    }
  }

  void selectSort(AppsSort sort) {
    if (_sort == sort) return;
    _sort = sort;
    refresh();
  }

  void setQuery(String query) {
    final trimmed = query.trim();
    _queryDebounce?.cancel();
    if (_query == trimmed) return;
    _queryDebounce = Timer(_queryDelay, () {
      _query = trimmed;
      refresh();
    });
  }

  static const Duration _loadErrorCooldown = Duration(seconds: 3);
  final Stopwatch _sinceLoadError = Stopwatch();

  Future<void> refresh() async {
    if (_disposed) return;
    _catalogCards.clear();
    _catalogAliases.clear();
    _search = null;
    _authors.clear();
    _reachedEnd = false;
    _generation++;
    _catalogFeed = CatalogFeed(api);
    _feedState = const CatalogLoadState.done();
    _sinceLoadError
      ..stop()
      ..reset();
    notifyListeners();
    await loadMore();
  }

  Future<void> loadMore() async {
    if (_feedState.isLoading || _reachedEnd) return;
    if (_sinceLoadError.isRunning &&
        _sinceLoadError.elapsed < _loadErrorCooldown) {
      return;
    }
    final generation = _generation;
    final feed = _catalogFeed;
    final view = _searchView;
    final query = _query;
    _feedState = const CatalogLoadState.loading();
    notifyListeners();
    final previous = _inFlight;
    final done = Completer<void>();
    _inFlight = done.future;
    try {
      if (previous != null) await previous;
      if (_disposed || generation != _generation) return;
      switch (view) {
        case CatalogSearchView.everything:
          final result = query.isEmpty
              ? await api.fetchNewFeed()
              : await api.search(query);
          if (_disposed || generation != _generation) return;
          _search = result;
          IconResolver.instance.warmFromCatalog(result.items);
          _reachedEnd = true;
        case CatalogSearchView.authors:
          final page = await api.fetchAuthors(
            query: query,
            offset: _authors.length,
            limit: pageSize,
          );
          if (_disposed || generation != _generation) return;
          _authors.addAll(page);
          if (page.length < pageSize) _reachedEnd = true;
        case null:
          final items = await feed.next(
            limit: pageSize,
            sort: sort,
            category: _currentCategory,
            query: query,
            family: _family,
            authorId: authorId,
          );
          if (_disposed || generation != _generation) return;
          for (final card in items) {
            if (!_catalogAliases.add(card.alias)) continue;
            _catalogCards.add(card);
          }
          if (!feed.hasMore) _reachedEnd = true;
          IconResolver.instance.warmFromCatalog(items);
      }
      _feedState = const CatalogLoadState.done();
      _sinceLoadError
        ..stop()
        ..reset();
    } catch (e) {
      if (_disposed || generation != _generation) return;
      _feedState = CatalogLoadState.failed(e);
      _sinceLoadError
        ..reset()
        ..start();
    } finally {
      done.complete();
      if (!_disposed && generation == _generation) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _categoryGeneration++;
    _queryDebounce?.cancel();
    _backend.mode.removeListener(_onModeChanged);
    super.dispose();
  }
}
