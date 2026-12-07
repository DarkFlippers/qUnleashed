// The side bar of a wide window: its names, the button that folds them away,
// and where the names go in a window too narrow for them.
//
// It used to be fourteen icons with no text, no tooltip and nothing for a
// screen reader - `FlipperRailItem.label` was optional and no destination set
// it - so the only way to learn what one was for was to open it.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/app/nav_bar.dart';
import 'package:qunleashed/services/localization/gen/l10n_generated.dart';
import 'package:qunleashed/theme/theme.dart';

import 'view_size.dart';

final L10n _en = lookupL10n(const Locale('en'));

/// Wide enough for the names, and the default Windows window.
const Size _wide = Size(1280, 720);

/// Wider than tall, so the side bar, but under
/// [FlipperRootScaffold.expandableRailWidth].
const Size _narrowWide = Size(760, 480);

void main() {
  late List<String> tapped;
  late List<bool> toggled;

  setUp(() {
    tapped = [];
    toggled = [];
  });

  FlipperRailItem item(String label, {bool selected = false}) =>
      FlipperRailItem(
        icon: const Icon(Icons.circle, size: 22),
        label: label,
        color: Colors.red,
        selected: selected,
        onTap: () => tapped.add(label),
      );

  Future<void> pumpRail(
    WidgetTester tester, {
    Size size = _wide,
    bool expanded = true,
    FlipperRootTab tab = FlipperRootTab.archive,
    EdgeInsets padding = EdgeInsets.zero,
    bool disableAnimations = false,
    bool settle = true,
  }) async {
    sizeView(tester, size);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(padding: padding, disableAnimations: disableAnimations),
          child: child!,
        ),
        home: FlipperRootScaffold(
          currentTab: tab,
          onTabSelected: (tab) => tapped.add(tab.name),
          deviceLabel: 'Synced',
          deviceStatus: DeviceTabStatus.ready,
          railGroups: [
            FlipperRailGroup(title: 'Archive', [
              item('Files', selected: true),
              item('NFC'),
            ]),
            FlipperRailGroup([item('Tools')]),
          ],
          railExpanded: expanded,
          onRailExpandedChanged: toggled.add,
          child: const SizedBox.shrink(),
        ),
      ),
    );
    if (settle) await tester.pumpAndSettle();
  }

  /// The side bar's own width, border included.
  double railWidth(WidgetTester tester) =>
      tester.getSize(find.byType(AnimatedContainer).first).width;

  Finder toggle(String tooltip) => find.byTooltip(tooltip);

  group('with the names shown', () {
    testWidgets('draws every name, the group title and the device state', (
      tester,
    ) async {
      await pumpRail(tester);

      for (final name in ['Files', 'NFC', 'Tools', _en.navDevice, 'Synced']) {
        expect(find.text(name), findsOneWidget, reason: name);
      }
      expect(find.text('Archive'), findsOneWidget);
      expect(find.text(_en.appTitle), findsOneWidget);
    });

    testWidgets('adds no tooltip that says what is on screen already', (
      tester,
    ) async {
      await pumpRail(tester);
      expect(find.byTooltip('Files'), findsNothing);
      expect(find.byTooltip('${_en.navDevice}, Synced'), findsNothing);
    });

    testWidgets('is as wide as the names need', (tester) async {
      await pumpRail(tester);
      expect(railWidth(tester), 221);
    });

    testWidgets('the button folds the names away', (tester) async {
      await pumpRail(tester);
      await tester.tap(toggle(_en.navMenuCollapse));
      expect(toggled, [false]);
      expect(tapped, isEmpty, reason: 'the button is not a destination');
    });
  });

  group('with the names folded away', () {
    testWidgets('draws the icons alone', (tester) async {
      await pumpRail(tester, expanded: false);

      for (final name in ['Files', 'NFC', 'Tools', 'Archive', 'Synced']) {
        expect(find.text(name), findsNothing, reason: name);
      }
      expect(railWidth(tester), 59);
    });

    testWidgets('names every destination in its tooltip', (tester) async {
      await pumpRail(tester, expanded: false);

      for (final name in [
        'Files',
        'NFC',
        'Tools',
        '${_en.navDevice}, Synced',
      ]) {
        expect(find.byTooltip(name), findsOneWidget, reason: name);
      }
    });

    testWidgets('the button brings the names back', (tester) async {
      await pumpRail(tester, expanded: false);
      await tester.tap(toggle(_en.navMenuExpand));
      expect(toggled, [true]);
    });
  });

  for (final expanded in [true, false]) {
    testWidgets('a screen reader hears each destination once, by name, '
        '${expanded ? 'with' : 'without'} the names shown', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpRail(tester, expanded: expanded);

      expect(
        tester.getSemantics(
          find
              .ancestor(
                of: find.byIcon(Icons.circle).first,
                matching: find.byType(Semantics),
              )
              .first,
        ),
        isSemantics(
          label: 'Files',
          isButton: true,
          isSelected: true,
          hasSelectedState: true,
          hasTapAction: true,
          isFocusable: true,
        ),
      );
      // The text beside the icon is the label, and is not read a second time
      // from a node of its own; neither is the tooltip.
      expect(find.semantics.byLabel('Files'), findsOne);
      expect(find.semantics.byLabel('${_en.navDevice}, Synced'), findsOne);
      expect(find.semantics.byLabel('NFC'), findsOne);
      expect(
        find.semantics.byPredicate((node) => node.tooltip.isNotEmpty),
        findsNothing,
      );
      semantics.dispose();
    });
  }

  testWidgets('a screen reader hears whether the names are shown', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpRail(tester);
    expect(find.semantics.byLabel(_en.navMenuCollapse), findsOne);
    expect(
      tester.getSemantics(
        find
            .ancestor(
              of: find.byIcon(Icons.menu_rounded),
              matching: find.byType(Semantics),
            )
            .first,
      ),
      isSemantics(
        label: _en.navMenuCollapse,
        isButton: true,
        hasExpandedState: true,
        isExpanded: true,
        hasTapAction: true,
      ),
    );
    semantics.dispose();
  });

  testWidgets('folding and unfolding never lays a name out too wide', (
    tester,
  ) async {
    // The bar animates its width, and every frame of that is a width the
    // names were not laid out for. A `RenderFlex` overflow or an unbounded
    // `OverflowBox` is an exception in a test, so frame by frame is the
    // check.
    await pumpRail(tester);
    for (final expanded in [false, true, false]) {
      await pumpRail(tester, expanded: expanded);
      for (var i = 0; i < 16; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.takeException(), isNull, reason: 'frame $i');
      }
    }
  });

  for (final disableAnimations in [false, true]) {
    testWidgets('${disableAnimations ? 'jumps' : 'animates'} to its new '
        'width${disableAnimations ? ' with animations off' : ''}', (
      tester,
    ) async {
      await pumpRail(
        tester,
        expanded: false,
        disableAnimations: disableAnimations,
      );
      await pumpRail(
        tester,
        disableAnimations: disableAnimations,
        settle: false,
      );
      await tester.pump(const Duration(milliseconds: 100));

      final halfway = railWidth(tester);
      if (disableAnimations) {
        expect(halfway, 221);
      } else {
        expect(halfway, inExclusiveRange(59, 221));
      }
      await tester.pumpAndSettle();
      expect(railWidth(tester), 221);
    });
  }

  testWidgets('keeps a notch on the left out of the buttons', (tester) async {
    // A phone held sideways has its notch or cutout on the left, and the
    // bar's `SafeArea` used to take it out of the 58 - the buttons were left
    // the rest. It is added to the width instead.
    await pumpRail(
      tester,
      expanded: false,
      padding: const EdgeInsets.only(left: 40),
    );
    expect(railWidth(tester), 59 + 40);
    expect(
      tester
          .getSize(
            find.ancestor(
              of: find.byIcon(Icons.circle).first,
              matching: find.byType(InkWell),
            ),
          )
          .width,
      44,
    );
  });

  group('in a window too narrow for the names', () {
    testWidgets('keeps the icons whatever the user chose', (tester) async {
      await pumpRail(tester, size: _narrowWide);
      expect(find.text('Files'), findsNothing);
      expect(railWidth(tester), 59);
    });

    testWidgets('the button opens the names over the page and leaves the '
        'choice alone', (tester) async {
      await pumpRail(tester, size: _narrowWide, expanded: false);

      await tester.tap(
        toggle(
          MaterialLocalizations.of(
            tester.element(find.byType(FlipperRootScaffold)),
          ).openAppDrawerTooltip,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(Drawer), findsOneWidget);
      expect(find.text('Files'), findsOneWidget);
      expect(find.text('Archive'), findsOneWidget);
      expect(find.text('Synced'), findsOneWidget);
      expect(toggled, isEmpty, reason: 'the stored choice is not this');
    });

    testWidgets('choosing a destination there closes it and goes there', (
      tester,
    ) async {
      await pumpRail(tester, size: _narrowWide);
      final context = tester.element(find.byType(FlipperRootScaffold));
      await tester.tap(
        toggle(MaterialLocalizations.of(context).openAppDrawerTooltip),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('NFC'));
      await tester.pumpAndSettle();

      expect(tapped, ['NFC']);
      expect(find.byType(Drawer), findsNothing);
    });

    testWidgets('and its own button closes it', (tester) async {
      await pumpRail(tester, size: _narrowWide);
      final strings = MaterialLocalizations.of(
        tester.element(find.byType(FlipperRootScaffold)),
      );
      await tester.tap(toggle(strings.openAppDrawerTooltip));
      await tester.pumpAndSettle();

      await tester.tap(toggle(strings.closeButtonTooltip));
      await tester.pumpAndSettle();

      expect(find.byType(Drawer), findsNothing);
      expect(tapped, isEmpty);
    });
  });

  testWidgets('a wide window has no drawer to open', (tester) async {
    // The names have a column of their own there; a drawer as well would be a
    // second way to the same place, and a stray edge swipe would open it.
    await pumpRail(tester);
    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
    expect(scaffold.drawer, isNull);
  });
}
