import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/apps/catalog/widgets/sort_button.dart';
import 'package:qunleashed/pages/apps/data/catalog_api.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/theme/theme.dart';

import 'view_size.dart';

/// The sort button opens one menu on every window: a phone gets the same
/// menu under the chip as a desktop does, never a bottom sheet of its own.
void main() {
  Future<List<AppsSort>> pumpButton(
    WidgetTester tester, {
    AppsSort value = AppsSort.newUpdates,
  }) async {
    final picked = <AppsSort>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: CatalogSortButton(
              value: value,
              onChanged: picked.add,
              allowed: AppsSort.values.toSet(),
            ),
          ),
        ),
      ),
    );
    return picked;
  }

  Finder menuItem(String label) => find.widgetWithText(MenuItemButton, label);

  testWidgets('a phone-width window opens the menu, not a sheet', (
    tester,
  ) async {
    sizeView(tester, const Size(360, 800));
    final picked = await pumpButton(tester);

    await tester.tap(find.byType(ActionChip));
    await tester.pumpAndSettle();

    expect(find.byType(BottomSheet), findsNothing);
    expect(menuItem(l10n.sortFieldReleased), findsOneWidget);

    // A date keeps the direction already picked and leaves the menu open.
    await tester.tap(menuItem(l10n.sortFieldReleased));
    await tester.pumpAndSettle();
    expect(picked, [AppsSort.newReleases]);

    // The direction applies to the field the button shows.
    await tester.tap(menuItem(l10n.catalogSortOldestFirst));
    await tester.pumpAndSettle();
    expect(picked, [AppsSort.newReleases, AppsSort.oldUpdates]);
  });

  testWidgets('a field with one direction is picked as itself', (tester) async {
    sizeView(tester, const Size(360, 800));
    final picked = await pumpButton(tester);

    await tester.tap(find.byType(ActionChip));
    await tester.pumpAndSettle();
    await tester.tap(menuItem(l10n.sortFieldName));
    await tester.pumpAndSettle();

    expect(picked, [AppsSort.alphabetical]);
    // It closes the menu: nothing else is left to decide.
    expect(find.byType(MenuItemButton), findsNothing);
  });

  // The chip shows the field and an arrow; a screen reader hears both, in
  // words, the field first.
  final spoken = <AppsSort, String Function()>{
    AppsSort.newUpdates: () =>
        '${l10n.catalogSortTitle}: ${l10n.sortFieldUpdated}, '
        '${l10n.sortNewestFirst}',
    AppsSort.oldReleases: () =>
        '${l10n.catalogSortTitle}: ${l10n.sortFieldReleased}, '
        '${l10n.catalogSortOldestFirst}',
    // A v1 order has one direction, so there is none to name.
    AppsSort.popularWeek: () =>
        '${l10n.catalogSortTitle}: ${l10n.sortPopularWeek}',
  };
  for (final MapEntry(key: sort, value: label) in spoken.entries) {
    testWidgets('the chip reads ${sort.name} as its field and direction', (
      tester,
    ) async {
      await pumpButton(tester, value: sort);
      expect(
        tester.getSemantics(find.byType(ActionChip)),
        matchesSemantics(label: label(), isButton: true),
      );
    });
  }
}
