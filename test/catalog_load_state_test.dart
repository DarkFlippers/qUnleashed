import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/apps/catalog/controller.dart';
import 'package:qunleashed/pages/apps/data/catalog_api.dart';
import 'package:qunleashed/pages/apps/data/models/card.dart';
import 'package:qunleashed/pages/apps/data/models/category.dart';

/// The feed and the categories each have one load state, resolved in the
/// controller: a load in flight is loading whatever failed before it, and an
/// error belongs to a load that settled on one. The error the page reads puts
/// the feed's first, but only while the feed is actually failed.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final feedDown = StateError('feed down');
  final categoriesDown = StateError('categories down');

  late _ScriptedApi api;
  late _ApiController ctrl;

  setUp(() {
    api = _ScriptedApi();
    // Not the apps family: its categories go through the process-wide
    // registry and its bundled list, which this file is not about.
    ctrl = _ApiController(api);
    addTearDown(ctrl.dispose);
  });

  test(
    'a categories retry in flight over a failure reads as loading',
    () async {
      api.categories = () => throw categoriesDown;
      await ctrl.loadCategories();
      expect(ctrl.categoriesState.hasFailed, isTrue);
      expect(ctrl.categoriesState.isLoading, isFalse);
      expect(ctrl.lastError, same(categoriesDown));

      final retry = Completer<List<AppCategory>>();
      api.categories = () => retry.future;
      final retrying = ctrl.loadCategories();
      await pumpEventQueue();

      expect(ctrl.categoriesState.isLoading, isTrue);
      expect(ctrl.categoriesState.hasFailed, isFalse);
      expect(ctrl.awaitingCategories, isTrue);
      expect(ctrl.lastError, isNull);

      retry.complete(const [AppCategory(id: 'a', name: 'A', color: 'FFFFFF')]);
      await retrying;
      expect(ctrl.categoriesState.isLoading, isFalse);
      expect(ctrl.categoriesState.hasFailed, isFalse);
      expect(ctrl.awaitingCategories, isFalse);
    },
  );

  test('a feed retry in flight over a failure reads as loading', () async {
    api.apps = () => throw feedDown;
    await ctrl.refresh();
    expect(ctrl.feedState.hasFailed, isTrue);
    expect(ctrl.lastError, same(feedDown));

    final retry = Completer<List<AppCard>>();
    api.apps = () => retry.future;
    final retrying = ctrl.refresh();
    await pumpEventQueue();

    expect(ctrl.feedState.isLoading, isTrue);
    expect(ctrl.feedState.hasFailed, isFalse);
    expect(ctrl.lastError, isNull);

    retry.complete(const []);
    await retrying;
    expect(ctrl.feedState.isLoading, isFalse);
  });

  test('a categories failure shows while the feed is fine', () async {
    api.categories = () => throw categoriesDown;
    api.apps = () async => const [];
    await ctrl.loadCategories();
    await ctrl.refresh();

    expect(ctrl.feedState.hasFailed, isFalse);
    expect(ctrl.feedState.isLoading, isFalse);
    expect(ctrl.categoriesState.error, same(categoriesDown));
    expect(ctrl.lastError, same(categoriesDown));
  });

  test('a feed that failed and then loaded reports no error', () async {
    api.apps = () => throw feedDown;
    await ctrl.refresh();
    expect(ctrl.lastError, same(feedDown));

    api.apps = () async => const [];
    await ctrl.refresh();
    expect(ctrl.feedState.hasFailed, isFalse);
    expect(ctrl.lastError, isNull);
  });

  test('a feed that recovers no longer hides a categories failure', () async {
    api.categories = () => throw categoriesDown;
    api.apps = () => throw feedDown;
    await ctrl.loadCategories();
    await ctrl.refresh();
    expect(ctrl.lastError, same(feedDown));

    api.apps = () async => const [];
    await ctrl.refresh();
    expect(ctrl.lastError, same(categoriesDown));
  });
}

/// Answers the feed and the categories with whatever the test put in
/// [apps] and [categories] last, with no network.
class _ScriptedApi extends AppsCatalogApi {
  Future<List<AppCard>> Function() apps = () async => const [];
  Future<List<AppCategory>> Function() categories = () async => const [];

  @override
  Future<AppsPage> fetchApps({
    int offset = 0,
    int limit = 48,
    AppsSort sortBy = AppsSort.newUpdates,
    String? categoryId,
    String? query,
    bool? isLatestReleaseVersion,
    bool? hasVersion,
    CatalogFamily family = CatalogFamily.apps,
    String? authorId,
  }) async {
    final items = await apps();
    return AppsPage(
      items: items,
      offset: offset,
      limit: limit,
      seen: items.length,
    );
  }

  @override
  Future<List<AppCategory>> fetchCategories({
    int limit = 500,
    CatalogFamily family = CatalogFamily.apps,
  }) => categories();
}

/// The real controller on [_ScriptedApi], on the animations.
class _ApiController extends AppsCatalogController {
  _ApiController(this._api) : super(family: CatalogFamily.animations);

  final AppsCatalogApi _api;

  @override
  AppsCatalogApi get api => _api;
}
