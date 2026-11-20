import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:qunleashed/pages/apps/catalog/controller.dart';
import 'package:qunleashed/pages/apps/catalog/detail_page.dart';
import 'package:qunleashed/pages/apps/catalog/widgets/author_card.dart';
import 'package:qunleashed/pages/apps/data/catalog_api.dart';
import 'package:qunleashed/pages/apps/data/models/author.dart';
import 'package:qunleashed/pages/apps/data/models/detail.dart';

import 'firmware_fixture.dart';

/// An app's authors are asked for together, not one after another, and what
/// comes back is drawn in one rebuild of the page rather than one per author.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues(const {}));

  const ids = ['first', 'second', 'third'];

  AppDetail detailFixture() => AppDetail.fromJson({
    'id': 'test-app-uid',
    'alias': 'test-app',
    'category_id': 'Tools',
    'author': 'first',
    'authors': [
      for (final id in ids) {'id': id, 'name': id},
    ],
    'current_version': {
      'id': 'test-version',
      'name': 'Test App',
      'version': '1.0',
    },
  });

  AuthorsStrip stripIn(WidgetTester tester) => tester.widget<AuthorsStrip>(
    find.byType(AuthorsStrip, skipOffstage: false),
  );

  testWidgets('three authors start together and land in one rebuild', (
    tester,
  ) async {
    final api = _AuthorsApi(detailFixture());
    final controller = _ApiController(api);
    addTearDown(controller.dispose);
    final (device, _) = mountedDevice();

    await tester.pumpWidget(
      wrapWithDevice(
        AppDetailPage(
          alias: 'test-app',
          controller: controller,
          family: CatalogFamily.apps,
        ),
        device,
      ),
    );
    await tester.pump();
    await tester.pump();

    // The detail is in, and none of the authors has answered yet: every
    // fetch has started all the same.
    expect(api.asked, ids);
    final strips = <AuthorsStrip>{stripIn(tester)};
    expect(strips.single.authors.map((a) => a.author.id), ids);
    expect(strips.single.authors.every((a) => a.counts.isEmpty), isTrue);

    // Answered last to first: the first author's is the one that finishes
    // the set.
    for (final id in ids.reversed) {
      api.pending[id]!.complete(
        AuthorSummary(
          author: AppAuthor(id: id, name: 'Full $id'),
          counts: const {'application': 1},
        ),
      );
      // The second pump draws a frame scheduled from what the first one's
      // microtasks did.
      await tester.pump();
      await tester.pump();
      strips.add(stripIn(tester));
    }

    // One strip from before the answers, one from the rebuild they shared.
    expect(strips, hasLength(2));
    expect(stripIn(tester).authors.map((a) => a.name), [
      for (final id in ids) 'Full $id',
    ]);

    await closeDevice(tester, device);
  });

  testWidgets('one author that fails costs only its own card', (tester) async {
    final api = _AuthorsApi(detailFixture());
    final controller = _ApiController(api);
    addTearDown(controller.dispose);
    final (device, _) = mountedDevice();

    await tester.pumpWidget(
      wrapWithDevice(
        AppDetailPage(
          alias: 'test-app',
          controller: controller,
          family: CatalogFamily.apps,
        ),
        device,
      ),
    );
    await tester.pump();
    await tester.pump();

    api.pending['second']!.completeError(StateError('no such author'));
    for (final id in ['first', 'third']) {
      api.pending[id]!.complete(
        AuthorSummary(
          author: AppAuthor(id: id, name: 'Full $id'),
          counts: const {'application': 1},
        ),
      );
    }
    await tester.pump();
    await tester.pump();

    expect(stripIn(tester).authors.map((a) => a.name), [
      'Full first',
      'second',
      'Full third',
    ]);

    await closeDevice(tester, device);
  });
}

/// Answers `fetchApp` at once and holds every `fetchAuthor` until the test
/// completes it.
class _AuthorsApi extends AppsCatalogApi {
  _AuthorsApi(this.detail);

  final AppDetail detail;
  final asked = <String>[];
  final pending = <String, Completer<AuthorSummary>>{};

  @override
  bool get hasV1 => true;

  @override
  Future<AppDetail> fetchApp(
    String idOrAlias, {
    bool? isLatestReleaseVersion,
    CatalogFamily family = CatalogFamily.apps,
    String? app,
    bool fresh = false,
  }) async => detail;

  @override
  Future<AuthorSummary> fetchAuthor(String id) {
    asked.add(id);
    return (pending[id] = Completer<AuthorSummary>()).future;
  }
}

/// The real controller on [_AuthorsApi]. `initialize()` is never called.
class _ApiController extends AppsCatalogController {
  _ApiController(this._api);

  final AppsCatalogApi _api;

  @override
  AppsCatalogApi get api => _api;
}
