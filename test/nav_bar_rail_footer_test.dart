// Where the desktop rail draws its footer (the update badge), and how its
// buttons tell a selected destination from that badge.
//
// It used to follow the last destination inside the rail's scroll, so it sat
// in the middle of a tall window and below the fold of a short one - and a
// sign that a newer build is waiting is worth nothing where it is not seen.
// It is pinned to the foot of the rail now, outside the scroll.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/app/nav_bar.dart';
import 'package:qunleashed/services/localization/gen/l10n_generated.dart';
import 'package:qunleashed/theme/theme.dart';

import 'view_size.dart';

const _footer = Key('footer');

FlipperRailItem _item({bool selected = false, bool filled = false}) =>
    FlipperRailItem(
      icon: const Icon(Icons.circle),
      label: 'item',
      color: Colors.red,
      selected: selected,
      filled: filled,
      onTap: () {},
    );

void main() {
  Future<void> pumpRail(
    WidgetTester tester, {
    required int destinations,
    bool expanded = false,
  }) async {
    sizeView(tester, const Size(1000, 600));
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: FlipperRootScaffold(
          currentTab: FlipperRootTab.device,
          onTabSelected: (_) {},
          deviceLabel: 'Synced',
          deviceStatus: DeviceTabStatus.ready,
          railGroups: [
            FlipperRailGroup([for (var i = 0; i < destinations; i++) _item()]),
          ],
          railExpanded: expanded,
          onRailExpandedChanged: (_) {},
          railFooter: const SizedBox(key: _footer, width: 44, height: 40),
          child: const SizedBox.shrink(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final expanded in [false, true]) {
    final names = expanded ? 'with names' : 'without names';

    testWidgets('sits at the foot of the rail on a layer of its own, not under '
        'the last destination, $names', (tester) async {
      await pumpRail(tester, destinations: 3, expanded: expanded);
      // Three destinations end near the top; the footer is 8 above the
      // bottom.
      expect(tester.getBottomLeft(find.byKey(_footer)).dy, 600 - 8);
      // On a layer of its own: the badge's ring, spinning, repaints only that.
      final layer = tester.widget<RepaintBoundary>(
        find
            .ancestor(
              of: find.byKey(_footer),
              matching: find.byType(RepaintBoundary),
            )
            .first,
      );
      expect(layer.child?.key, _footer);
    });
  }

  testWidgets('stays in view while the destinations scroll past it', (
    tester,
  ) async {
    // 20 destinations of 46 each, plus the device one and the toggle above
    // them, overflow a 600-high window.
    await pumpRail(tester, destinations: 20);
    expect(tester.getBottomLeft(find.byKey(_footer)).dy, 600 - 8);

    await tester.drag(
      find.byType(SingleChildScrollView),
      const Offset(0, -300),
    );
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(find.byKey(_footer)).dy, 600 - 8);
    // The destinations above it did move: they scroll, the footer does not.
    expect(tester.getTopLeft(find.byIcon(Icons.circle).first).dy, lessThan(0));

    // And scrolled to the end, the last one clears the footer rather than
    // sitting under it.
    await tester.drag(
      find.byType(SingleChildScrollView),
      const Offset(0, -2000),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getBottomLeft(find.byIcon(Icons.circle).last).dy,
      lessThanOrEqualTo(tester.getTopLeft(find.byKey(_footer)).dy),
    );
  });

  for (final (brightness, tint) in [
    (Brightness.dark, 0.20),
    (Brightness.light, 0.14),
  ]) {
    testWidgets('tints a selected destination in the ${brightness.name} '
        'theme, and fills only the badge', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(brightness, const Color(0xFFCC241D)),
          home: Scaffold(
            body: Column(
              children: [
                FlipperRailButton(key: const Key('plain'), item: _item()),
                FlipperRailButton(
                  key: const Key('selected'),
                  item: _item(selected: true),
                ),
                FlipperRailButton(
                  key: const Key('filled'),
                  item: _item(filled: true),
                ),
              ],
            ),
          ),
        ),
      );
      Color? fillOf(String key) => tester
          .widget<Material>(
            find
                .descendant(
                  of: find.byKey(Key(key)),
                  matching: find.byType(Material),
                )
                .first,
          )
          .color;
      expect(fillOf('plain'), Colors.transparent);
      // The theme's tint: a solid fill is the badge's alone.
      expect(fillOf('selected'), Colors.red.withValues(alpha: tint));
      expect(fillOf('filled'), Colors.red);
    });
  }
}
