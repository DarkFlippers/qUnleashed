import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:qunleashed/pages/apps/catalog/controller.dart';
import 'package:qunleashed/pages/apps/catalog/page.dart';
import 'package:qunleashed/pages/apps/catalog/widgets/action_button.dart';
import 'package:qunleashed/pages/apps/catalog/widgets/catalog_grid.dart';
import 'package:qunleashed/pages/apps/catalog/widgets/catalog_tabs.dart';
import 'package:qunleashed/pages/apps/catalog/widgets/mode_badge.dart';
import 'package:qunleashed/pages/apps/data/catalog_api.dart';
import 'package:qunleashed/pages/apps/data/models/card.dart';
import 'package:qunleashed/theme/theme.dart';

/// What an install's progress rebuilds on the catalog page, and what it does
/// not.
///
/// The install engine reports progress through a 150 ms throttle, and the
/// page used to rebuild everything on it - bar, tabs, chips, grid, footer -
/// for each step, about seven times a second for as long as an install ran.
/// Install state now reaches only the widgets that show it: each card's
/// button and the mode badge. A change to the list still rebuilds the page.
///
/// Each case asserts a pair, the way `app_detail_rebuild_scope_test.dart`
/// does: "nothing rebuilt" also passes when the notification never arrived,
/// so the widget that is meant to hear it is shown to have rebuilt as well.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues(const {}));

  AppCard card(String alias) => AppCard(
    id: alias.padRight(24, '0'),
    alias: alias,
    categoryId: '',
    author: '',
    createdAt: 1,
    updatedAt: 1,
  );

  Future<_ScopedController> pumpCatalog(WidgetTester tester) async {
    final api = _FeedApi([card('first'), card('second')]);
    late _ScopedController controller;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
        home: CatalogView(
          newController: () => controller = _ScopedController(api),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // The page owns the controller and disposes it with itself.
    addTearDown(() => tester.pumpWidget(const SizedBox()));
    expect(find.byType(AppActionButton), findsNWidgets(2));
    return controller;
  }

  T one<T extends Widget>(WidgetTester tester) =>
      tester.widget<T>(find.byType(T, skipOffstage: false));

  AppActionButton firstButton(WidgetTester tester) =>
      tester.widgetList<AppActionButton>(find.byType(AppActionButton)).first;

  testWidgets('install progress rebuilds the buttons, not the page', (
    tester,
  ) async {
    final controller = await pumpCatalog(tester);

    final bar = one<SliverAppBar>(tester);
    final tabs = one<CatalogTabs>(tester);
    final grid = one<CatalogGrid>(tester);
    final button = firstButton(tester);
    final badge = one<CatalogModeBadge>(tester);

    controller.bump();
    await tester.pump();

    // The button and the badge heard it ...
    expect(firstButton(tester), isNot(same(button)));
    expect(one<CatalogModeBadge>(tester), isNot(same(badge)));
    // ... and nothing around them was rebuilt.
    expect(one<SliverAppBar>(tester), same(bar));
    expect(one<CatalogTabs>(tester), same(tabs));
    expect(one<CatalogGrid>(tester), same(grid));
  });

  testWidgets('a change to the feed still rebuilds the grid', (tester) async {
    final controller = await pumpCatalog(tester);

    final grid = one<CatalogGrid>(tester);
    final bar = one<SliverAppBar>(tester);

    controller.api.cards = [card('third')];
    await controller.refresh();
    await tester.pumpAndSettle();

    expect(one<CatalogGrid>(tester), isNot(same(grid)));
    expect(one<SliverAppBar>(tester), isNot(same(bar)));
    expect(find.byType(AppActionButton), findsOneWidget);
  });
}

/// One page of [cards], with no network.
class _FeedApi extends AppsCatalogApi {
  _FeedApi(this.cards);

  List<AppCard> cards;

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
  }) async => AppsPage(
    items: offset == 0 ? cards : const [],
    offset: offset,
    limit: limit,
    seen: offset == 0 ? cards.length : 0,
  );
}

/// The real controller on [_FeedApi], in the normal mode, with its install
/// state replaced by one the test notifies.
///
/// `initialize` only loads the feed: the real one resolves the mode against
/// the network and reads the device's manifests, neither of which this file
/// is about.
class _ScopedController extends AppsCatalogController {
  _ScopedController(this._api);

  final _FeedApi _api;
  final _installs = _Bump();
  final _mode = ValueNotifier(CatalogMode.normal);

  @override
  _FeedApi get api => _api;

  @override
  Listenable get installState => _installs;

  @override
  ValueListenable<CatalogMode> get mode => _mode;

  @override
  Future<void> initialize() => refresh();

  /// What an engine progress step does to the real [installState].
  void bump() => _installs.bump();

  @override
  void dispose() {
    _installs.dispose();
    _mode.dispose();
    super.dispose();
  }
}

class _Bump extends ChangeNotifier {
  void bump() => notifyListeners();
}
