import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/apps/catalog/controller.dart';
import 'package:qunleashed/pages/apps/data/catalog_api.dart';
import 'package:qunleashed/pages/apps/data/models/author.dart';
import 'package:qunleashed/pages/apps/data/models/card.dart';

/// The catalog's lists are read several times per build, mostly to ask
/// whether they are empty. They are views over the controller's own lists,
/// not a copy per read; and whether a search found anything is one scan
/// that means what asking `itemsOf` for every family did.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  AppCard card(String alias, {String? family}) => AppCard(
    id: alias.padRight(24, '0'),
    alias: alias,
    categoryId: '',
    author: '',
    family: family,
    createdAt: 1,
    updatedAt: 1,
  );

  AuthorSummary author(String id) => AuthorSummary(
    author: AppAuthor(id: id, name: id),
    counts: const {},
  );

  group('the controller', () {
    late _PagedApi api;
    late _ApiController ctrl;

    setUp(() {
      api = _PagedApi(
        apps: [for (var i = 0; i < 4; i++) card('app$i')],
        authors: [for (var i = 0; i < 4; i++) author('author$i')],
      );
      ctrl = _ApiController(api);
      addTearDown(ctrl.dispose);
    });

    test('apps is one list that follows what loads', () async {
      final first = ctrl.apps;
      expect(first, isEmpty);

      await ctrl.refresh();
      expect(ctrl.apps, same(first));
      expect(first.map((c) => c.alias), ['app0', 'app1']);

      await ctrl.loadMore();
      expect(ctrl.apps, same(first));
      expect(first.map((c) => c.alias), ['app0', 'app1', 'app2', 'app3']);
      expect(() => first.add(card('other')), throwsUnsupportedError);
    });

    test('authors is one list that follows what loads', () async {
      final first = ctrl.authors;
      expect(first, isEmpty);

      ctrl.selectSearchView(CatalogSearchView.authors);
      await pumpEventQueue();
      expect(ctrl.authors, same(first));
      expect(first.map((a) => a.id), ['author0', 'author1']);

      await ctrl.loadMore();
      expect(ctrl.authors, same(first));
      expect(first.map((a) => a.id), [
        'author0',
        'author1',
        'author2',
        'author3',
      ]);
      expect(() => first.add(author('other')), throwsUnsupportedError);
    });
  });

  group('a search has results', () {
    /// What the page asked before: an author, or a non-empty section.
    bool byItemsOf(CatalogSearch result) =>
        result.authors.isNotEmpty ||
        CatalogFamily.values.any((f) => result.itemsOf(f).isNotEmpty);

    CatalogSearch search({
      List<AppCard> items = const [],
      List<AuthorSummary> authors = const [],
    }) => CatalogSearch(
      query: '',
      items: items,
      totals: const {},
      authors: authors,
    );

    final cases = {
      'nothing': search(),
      'an author only': search(authors: [author('a')]),
      'an app': search(items: [card('a', family: 'application')]),
      'an animation': search(items: [card('a', family: 'animation')]),
      'a menu style': search(items: [card('a', family: 'menustyle')]),
      'a cli app': search(items: [card('a', family: 'cli')]),
      'an item of an unknown family': search(
        items: [card('a', family: 'firmware')],
      ),
      'an item with no family': search(items: [card('a')]),
      'an unknown family and an app': search(
        items: [
          card('a', family: 'firmware'),
          card('b', family: 'cli'),
        ],
      ),
      'an unknown family and an author': search(
        items: [card('a', family: 'firmware')],
        authors: [author('a')],
      ),
    };

    for (final MapEntry(key: name, value: result) in cases.entries) {
      test('agrees with itemsOf for $name', () {
        expect(result.hasResults, byItemsOf(result));
      });
    }

    test('is false for an item whose family is unknown', () {
      expect(cases['an item of an unknown family']!.hasResults, isFalse);
      expect(cases['an item with no family']!.hasResults, isFalse);
      expect(cases['an app']!.hasResults, isTrue);
    });
  });
}

/// Serves [apps] and [authors] two at a time, with no network.
class _PagedApi extends AppsCatalogApi {
  _PagedApi({required this.apps, required this.authors});

  final List<AppCard> apps;
  final List<AuthorSummary> authors;

  static const _page = 2;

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
    final items = apps.skip(offset).take(_page).toList();
    return AppsPage(
      items: items,
      offset: offset,
      limit: _page,
      seen: items.length,
    );
  }

  @override
  Future<List<AuthorSummary>> fetchAuthors({
    String? query,
    int offset = 0,
    int limit = 48,
  }) async => authors.skip(offset).take(limit).toList();
}

/// The real controller on [_PagedApi], two to a page.
class _ApiController extends AppsCatalogController {
  _ApiController(this._api) : super(pageSize: 2);

  final AppsCatalogApi _api;

  @override
  AppsCatalogApi get api => _api;
}
