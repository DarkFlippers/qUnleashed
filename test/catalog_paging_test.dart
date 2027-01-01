import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/apps/catalog/controller.dart';
import 'package:qunleashed/pages/apps/catalog/page.dart';
import 'package:qunleashed/pages/apps/data/apps_backend.dart';
import 'package:qunleashed/pages/apps/data/models/card.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'firmware_fixture.dart';
import 'pump_fresh.dart';
import 'view_size.dart';

/// When the catalog asks for its next page.
void main() {
  setUp(() => SharedPreferences.setMockInitialValues(const {}));

  // Two, because the change of size is told after the frame it came with. Not
  // `pumpAndSettle`: an empty list has a spinner, which never does.
  Future<void> frames(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  Future<_Catalog> open(WidgetTester tester, {required int apps}) async {
    final catalog = _Catalog(apps);
    await pumpFresh(
      tester,
      home: CatalogView(controller: catalog),
      // The widest that still has one column, near enough.
      window: const Size(740, 1280),
      // Every letter of the test font is as wide as it is high, and a card's
      // texts do not fit in it.
      textScale: 0.5,
    );
    await frames(tester);
    return catalog;
  }

  ScrollPosition position(WidgetTester tester) =>
      tester.state<ScrollableState>(find.byType(Scrollable).first).position;

  // The page is kept across the turn, and the list gets shorter under it.
  // #875.
  testWidgets('a turn that leaves it at the end asks', (tester) async {
    final catalog = await open(tester, apps: 48);
    position(tester).jumpTo(5000);
    await frames(tester);
    expect(catalog.asked, 0, reason: 'half of the list is still below');

    sizeView(tester, const Size(1280, 740));
    await frames(tester);

    expect(position(tester).extentAfter, 0);
    expect(catalog.asked, greaterThan(0));
  });

  testWidgets('a turn far from the end does not', (tester) async {
    final catalog = await open(tester, apps: 48);

    sizeView(tester, const Size(1280, 740));
    await frames(tester);

    expect(catalog.asked, 0);
  });

  testWidgets('nor does a list with nothing in it yet', (tester) async {
    final catalog = await open(tester, apps: 0);

    sizeView(tester, const Size(1280, 740));
    await frames(tester);

    expect(catalog.asked, 0);
  });
}

/// Holds [count] apps, and counts how often more are asked for.
class _Catalog extends AppsCatalogController {
  _Catalog(int count)
    : apps = [
        for (var i = 0; i < count; i++)
          AppCard.fromJson({
            'id': 'app$i',
            'alias': 'app$i',
            'current_version': {'id': 'v', 'name': 'App $i', 'version': '1.0'},
          }),
      ],
      super(
        backend: AppsBackend(client: FakeFlipperClient())
          ..mode.value = CatalogMode.normal,
      );

  @override
  final List<AppCard> apps;

  int asked = 0;

  @override
  Future<void> initialize() async {}

  @override
  Future<void> loadMore() async => asked++;
}
