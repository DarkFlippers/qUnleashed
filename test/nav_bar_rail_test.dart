// The side bar of a wide window: its names, the button that folds them away,
// and where the names go in a window too narrow for them.
//
// It used to be fourteen icons with no text, no tooltip and nothing for a
// screen reader - `FlipperRailItem.label` was optional and no destination set
// it - so the only way to learn what one was for was to open it.
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/app/nav_bar.dart';
import 'package:qunleashed/components/page_pop_scope.dart';
import 'package:qunleashed/services/localization/gen/l10n_generated.dart';
import 'package:qunleashed/theme/theme.dart';

import 'view_size.dart';

final L10n _en = lookupL10n(const Locale('en'));

/// Wide enough for the names, and the default Windows window.
const Size _wide = Size(1280, 720);

/// Wider than tall, so the side bar, but under
/// [FlipperRootScaffold.expandableRailWidth].
const Size _narrowWide = Size(760, 480);

/// Taller than wide, so the bottom bar.
const Size _portrait = Size(480, 760);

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
    Widget page = const SizedBox.shrink(),
    NotificationListenerCallback<NavigationNotification>?
    onNavigationNotification,
  }) async {
    sizeView(tester, size);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        onNavigationNotification: onNavigationNotification,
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
          child: page,
        ),
      ),
    );
    if (settle) await tester.pumpAndSettle();
  }

  /// The side bar's own width, border included and any cutout beside it not.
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

    testWidgets('is its expanded width', (tester) async {
      await pumpRail(tester);
      expect(railWidth(tester), 221);
    });

    testWidgets('the button asks to fold the names away', (tester) async {
      await pumpRail(tester);
      await tester.tap(toggle(_en.navMenuCollapse));
      expect(toggled, [false]);
      expect(tapped, isEmpty, reason: 'the button is not a destination');
    });

    testWidgets('the device destination goes to the device page, and is '
        'heard as selected there', (tester) async {
      // Built by the scaffold rather than handed in with the rest, so the
      // destinations the shell passes cannot stand in for it.
      final semantics = tester.ensureSemantics();
      await pumpRail(tester);
      await tester.tap(find.text(_en.navDevice));
      expect(tapped, ['device']);

      await pumpRail(tester, tab: FlipperRootTab.device);
      expect(
        tester.getSemantics(
          find
              .ancestor(
                of: find.byType(FlipperRailIcon),
                matching: find.byType(Semantics),
              )
              .first,
        ),
        isSemantics(
          label: '${_en.navDevice}, Synced',
          isButton: true,
          isSelected: true,
          hasSelectedState: true,
          hasTapAction: true,
          isFocusable: true,
        ),
      );
      semantics.dispose();
    });
  });

  group('with the names folded away', () {
    testWidgets('draws the icons alone', (tester) async {
      await pumpRail(tester, expanded: false);

      for (final name in [
        'Files',
        'NFC',
        'Tools',
        'Archive',
        'Synced',
        _en.appTitle,
      ]) {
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

    testWidgets('the button asks to bring the names back', (tester) async {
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

  for (final expanded in [true, false]) {
    testWidgets('a screen reader hears that the names are '
        '${expanded ? 'shown' : 'folded away'}', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpRail(tester, expanded: expanded);
      final label = expanded ? _en.navMenuCollapse : _en.navMenuExpand;
      expect(find.semantics.byLabel(label), findsOne);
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
          label: label,
          isButton: true,
          hasExpandedState: true,
          isExpanded: expanded,
          hasTapAction: true,
        ),
      );
      semantics.dispose();
    });
  }

  testWidgets('folding and unfolding moves no icon and rewraps no name', (
    tester,
  ) async {
    // The bar animates its width, and every frame of that is a width the
    // names were not laid out for, so the check is each frame's - the settle
    // runs the animation in steps too coarse to see either fault.
    //
    // The names are laid out once at the bar's end width - 162, less the
    // text's own 12 - and uncovered as the bar grows; they leave the tree on
    // the fold's first frame, so the unfold is where that is seen. An icon
    // keeps its place at the start of its button: drawn alone in a button
    // still stretched to the expanded width, it was centred there on the
    // fold's first frame.
    await pumpRail(tester);
    double iconLeft() => tester.getTopLeft(find.byIcon(Icons.circle).first).dx;
    final left = iconLeft();

    for (final expanded in [false, true, false]) {
      await pumpRail(tester, expanded: expanded, settle: false);
      for (var frame = 0; frame < 16; frame++) {
        final at = '${expanded ? 'unfolding' : 'folding'}, frame $frame';
        expect(tester.takeException(), isNull, reason: at);
        expect(iconLeft(), left, reason: at);
        for (final name in find.text('NFC').evaluate()) {
          expect(
            (name.renderObject! as RenderBox).constraints.maxWidth,
            150,
            reason: at,
          );
        }
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pumpAndSettle();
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
    // the rest. It is added to the width instead, beside the part that
    // animates.
    await pumpRail(
      tester,
      expanded: false,
      padding: const EdgeInsets.only(left: 40),
    );
    expect(tester.getTopLeft(find.byType(AnimatedContainer).first).dx, 40);
    expect(railWidth(tester), 59);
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

    testWidgets('which is under 800 between the cutouts', (tester) async {
      Future<bool> namesAt(Size size, [EdgeInsets padding = EdgeInsets.zero]) =>
          pumpRail(
            tester,
            size: size,
            padding: padding,
          ).then((_) => find.text('Files').evaluate().isNotEmpty);

      expect(await namesAt(const Size(800, 600)), isTrue);
      expect(await namesAt(const Size(799, 600)), isFalse);
      // A long phone held sideways: 852 of screen, 734 between its cutouts.
      expect(
        await namesAt(
          const Size(852, 393),
          const EdgeInsets.symmetric(horizontal: 59),
        ),
        isFalse,
      );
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

    testWidgets('back closes it before a page that refuses back hears it', (
      tester,
    ) async {
      // Files refuses every pop so that back walks up its folders, and it
      // stays mounted once visited - so back walked it up a folder a press
      // behind the open drawer, because a route asks its pages' vetoes before
      // its drawer's entry. `PagePopScope` is how such a page steps aside.
      final heard = <bool>[];
      await pumpRail(
        tester,
        size: _narrowWide,
        page: PagePopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) => heard.add(didPop),
          child: const SizedBox.expand(),
        ),
      );
      await tester.tap(
        toggle(
          MaterialLocalizations.of(
            tester.element(find.byType(FlipperRootScaffold)),
          ).openAppDrawerTooltip,
        ),
      );
      await tester.pumpAndSettle();

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(Drawer), findsNothing);
      expect(heard, isEmpty, reason: "the page heard the drawer's back");

      // The control: with the drawer shut, back is the page's again.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(heard, [false]);
    });

    // Without this, Android 16 keeps back for itself on a route where nothing
    // else claims it - the device page, say - and back with the drawer out
    // sends the app to the home screen. `handlePopRoute` above starts after
    // the system has already chosen to ask the app, so it cannot see this;
    // what the app tells the system is the claim.
    //
    // Closed by a slow drag as well as by its button, because a drag past
    // halfway reports the drawer closed while it is still on the route, and
    // the report on release never reaches the shell: that path left the
    // system believing the app handled back, and back finished it.
    for (final (how, close) in <(String, Future<void> Function(WidgetTester))>[
      (
        'its button',
        (tester) => tester.tap(
          toggle(
            MaterialLocalizations.of(
              tester.element(find.byType(FlipperRootScaffold)),
            ).closeButtonTooltip,
          ),
        ),
      ),
      (
        'a slow drag',
        (tester) => tester.timedDrag(
          find.byType(Drawer),
          const Offset(-150, 0),
          const Duration(seconds: 1),
        ),
      ),
    ]) {
      testWidgets("and Android is told back is the app's while it is out, "
          'and not once $how has closed it', (tester) async {
        final told = <bool>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'SystemNavigator.setFrameworkHandlesBack') {
              told.add(call.arguments as bool);
            }
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );
        // A test starts with no lifecycle state, and the app tells the system
        // nothing until it has one.
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await pumpRail(tester, size: _narrowWide);
        expect(told, isNot(contains(true)), reason: 'nothing to handle yet');

        await tester.tap(
          toggle(
            MaterialLocalizations.of(
              tester.element(find.byType(FlipperRootScaffold)),
            ).openAppDrawerTooltip,
          ),
        );
        await tester.pumpAndSettle();
        expect(told.last, isTrue);

        await close(tester);
        await tester.pumpAndSettle();
        expect(find.byType(Drawer), findsNothing);
        expect(told.last, isFalse, reason: "back is the system's again");
      });
    }

    testWidgets('and asks once shut only at the end of the frame, where a '
        'listener may rebuild on the answer', (tester) async {
      // The drawer's content is disposed while the tree is locked, at the end
      // of the frame that shut it. A listener that sets state on what it hears
      // would throw there, which is why the route defers its own question to
      // the frame's end too.
      final heard = ValueNotifier<int>(0);
      addTearDown(heard.dispose);
      final phases = <SchedulerPhase>[];
      await pumpRail(
        tester,
        size: _narrowWide,
        onNavigationNotification: (_) {
          phases.add(SchedulerBinding.instance.schedulerPhase);
          heard.value++;
          return true;
        },
        page: ValueListenableBuilder<int>(
          valueListenable: heard,
          builder: (_, count, _) => Text('$count'),
        ),
      );
      await tester.tap(
        toggle(
          MaterialLocalizations.of(
            tester.element(find.byType(FlipperRootScaffold)),
          ).openAppDrawerTooltip,
        ),
      );
      await tester.pumpAndSettle();
      final beforeClose = phases.length;

      // A slow drag, so the close is reported mid-drag, between frames - and
      // the only question asked once a frame is over is the shut drawer's.
      await tester.timedDrag(
        find.byType(Drawer),
        const Offset(-150, 0),
        const Duration(seconds: 1),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        phases.skip(beforeClose),
        contains(SchedulerPhase.postFrameCallbacks),
        reason: 'it was asked',
      );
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

  for (final size in [_wide, _narrowWide, _portrait]) {
    testWidgets('no edge swipe opens the drawer at ${size.width.round()}x'
        '${size.height.round()}', (tester) async {
      // The drawer is in every layout, so the window can change shape under
      // an open one; only the narrow side bar's button is a way to it.
      await pumpRail(tester, size: size);
      await tester.dragFrom(
        Offset(2, size.height / 2),
        Offset(size.width / 2, 0),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Drawer), findsNothing);
    });
  }

  for (final (shape, size) in [('a wide', _wide), ('an upright', _portrait)]) {
    testWidgets('an open drawer stays open when the window turns $shape '
        'one, and stays shut once closed there', (tester) async {
      // A drawer dropped from the tree while open leaves its `Scaffold`
      // believing it is open - its close report comes from its `dispose`,
      // too late to be heard - and the next layout with a drawer drew it open
      // by itself: open it, maximise the window and restore it, or turn a
      // phone upright and back.
      await pumpRail(tester, size: _narrowWide);
      final strings = MaterialLocalizations.of(
        tester.element(find.byType(FlipperRootScaffold)),
      );
      await tester.tap(toggle(strings.openAppDrawerTooltip));
      await tester.pumpAndSettle();

      await pumpRail(tester, size: size);
      expect(find.byType(Drawer), findsOneWidget);
      await tester.tap(toggle(strings.closeButtonTooltip));
      await tester.pumpAndSettle();
      expect(find.byType(Drawer), findsNothing);

      await pumpRail(tester, size: _narrowWide);
      expect(find.byType(Drawer), findsNothing);
    });
  }
}
