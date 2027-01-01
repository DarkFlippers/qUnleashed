import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/servers.dart';
import 'package:qunleashed/services/location/position_feed.dart';
import 'package:qunleashed/services/location/scope.dart';
import 'package:qunleashed/app/app.dart';
import 'package:qunleashed/app/nav_bar.dart';
import 'package:qunleashed/app/rail_settings.dart';
import 'package:qunleashed/pages/archive/overview/controller.dart';
import 'package:qunleashed/pages/archive/overview/page.dart';
import 'package:qunleashed/pages/devices/page.dart';
import 'package:qunleashed/pages/tools/overview/page.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/permissions/center.dart';
import 'package:qunleashed/services/telemetry/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'diagnostics_prefs.dart';
import 'firmware_fixture.dart';
import 'view_size.dart';

/// What a notification is allowed to rebuild in the shell, and what it is not.
///
/// Three sources reach it and all three used to rebuild everything: the
/// five-second device-info poll (#407), archive activity (#410) and the
/// reporting switch (#415). The poll cases fire `setRecovering`; the archive
/// case fires `notifyListeners` on the controller; the switch case calls
/// `setShareLogs`. A fourth, the side bar's remembered fold, was built into
/// the same listener from the start and has a case of its own. 'the visible
/// slot survives a layout flip' fires none of them — it covers the locals the
/// #407 hoist created, which a layout flip is what moves.
///
/// The third reached the shell by a different route, which is why it is here
/// rather than in a file of its own: not a listener the shell added, but an
/// inherited dependency, registered by a single `DiagnosticsScope.of` in
/// `initState`'s post-frame callback. One read, for one decision - whether
/// ADR 0013 §1's notice is due - subscribing the element for the widget's
/// life, because nothing clears `Element._dependencies` on a rebuild. Since
/// #415 that read is `notifierOf` and the switch reaches the shell by no route
/// at all, which is what the case below asserts.
///
/// **§1's question is on screen in one case in this file**, which puts it there
/// on purpose: 'and the notice it raises moves the switch the app is holding'.
/// Every other case starts from `setUp(resetFirmwareState)`, whose store has it
/// answered.
///
/// `AppShell` holds the whole app: a `FlipperRootScaffold` whose `child` is an
/// `IndexedStack` carrying every tab the user has visited, all of them still
/// mounted. The only things in there that depend on either controller are
/// `deviceLabel` and `deviceStatus` — one string and one dot, read from the
/// device's `connectionState`, `device` and `deviceLoading` and, in the
/// `connected` case alone, the archive's `syncStatus` — drawn on the bottom
/// bar's device tab or the side bar's device destination. The wide layout
/// drew neither until the side bar could show names; it draws both now, so
/// on a wide window the device destination is the one thing in the
/// notification-dependent region that displays a value either controller can
/// change.
///
/// The two listener sources are not symmetric any more, and the archive case
/// turns on it. The shell listens to the **whole** device controller, so a
/// poll tick rebuilds the nav bar; it listens only to
/// `ArchiveController.syncStatus`, a `ValueNotifier`, so an archive
/// notification rebuilds nothing of the shell's at all.
///
/// Two things used to make a tick rebuild all of it, and both are needed:
///
///  * `_AppShellState.build` read the scope with the listening `DeviceScope.of`,
///    which subscribed the shell's own element — so the `ListenableBuilder`
///    below that read narrowed nothing, because the thing it was meant to
///    protect was being rebuilt from above it. `DeviceScope.notifierOf` keeps
///    the tick out of `_AppShellState.build`.
///  * the `IndexedStack` was constructed *inside* that builder, so even a
///    rebuild starting at the builder produced a new instance and re-ran every
///    mounted page's `build`. It is passed through `ListenableBuilder.child`
///    now, and `Element.updateChild` skips a child whose widget is the
///    identical instance.
///
/// **The witness is widget identity, not a scroll position**, and the first
/// draft got that wrong. A rebuilt `IndexedStack` *updates* its children
/// rather than tearing them down — `State` objects and scroll controllers
/// survive — so the cost is every page's `build` running twelve times a
/// minute, which a scroll offset cannot see. What identity sees is exactly the
/// mechanism: the same instance went through untouched, or a new one did not.
///
/// What identity *separates* is the hoisting, not `ListenableBuilder.child`
/// specifically — a builder closing over the hoisted `pages` local instead of
/// taking the `child` parameter hands back the same instance and passes every
/// case here. The `child:` form is the idiomatic spelling of the hoist, not a
/// second mechanism.
///
/// And these cases are not the only net under the `of` regression:
/// `test/device_scope_listen_test.dart` fails twice over if a listening read
/// comes back to `lib/app/` — the listening census reports `app: 1, up from
/// 0`, and the `notifierOf` census fails its per-area check with "no read
/// found in app at all". That matters, because the `railGroups` witness below
/// is defeated by memoising `_railGroups`, which is a plausible next
/// optimisation; the ratchet is what survives that.
///
/// **The tick is `setRecovering`, not a connection event**, and that is the
/// second thing the first draft got wrong. `FakeFlipperClient.arrive()` puts
/// an event on `connectionStream` and **both controllers are subscribed to
/// it**: `ArchiveController._onConnectionChange` notifies on every event, and
/// `DeviceController._onConnectionState` on every event that is not
/// `connecting`. So `arrive()`'s event reaches both, and a case built on a
/// rebuild or an identity witness cannot say which source the shell answered.
///
/// A case built on a *value* witness does not need to know — the value is the
/// claim, whatever fired. None of the device cases rests on one alone, and the
/// note at the foot of this file says why the one that wants to be cannot. The
/// wide case's value witness is drawn, not only carried, and like every device
/// case its tick is `setRecovering`, so its source is known by construction.
///
/// When the first draft ran, the archive side of that was a whole-shell
/// `setState` in `_AppShellState._onArchiveChanged`, so the device cases
/// failed outright. #410 removed that listener, which is why 'an archive
/// notification reaches the archive page and nothing else' exists.
///
/// So the device cases fire `setRecovering`, which notifies the device
/// controller alone, and the archive case fires `notifyListeners()` on the
/// controller itself.
///
/// Not `setDfuPresent` for the device half, which was the second attempt: the
/// controller subscribes `DfuDetector.presence` to it, and the detector's
/// one-second poll runs inside `pumpAndSettle` and pushes `false` straight
/// back - so the label returned to its old value and the assertion on it
/// failed for a reason that had nothing to do with the shell. `setRecovering`
/// also stops that detector, and `connectionState` checks `_recovering`
/// first. #407.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(resetFirmwareState);

  /// The app at [size], with a real controller, settled.
  ///
  /// The narrow cases use 360, the common Android baseline. They ran at 500
  /// until #411, because the device page's own header overflowed its `Row`
  /// below about 400 and `flutter_test` turns a layout overflow into a
  /// failure - so this file was failing on a bug of someone else's and the
  /// width was raised rather than the bug papered over. The header carries a
  /// flex factor now and `test/device_header_fit_test.dart` holds it to every
  /// phone width in every locale; this is the whole-app half of that.
  ///
  /// **The window is sized through [sizeView], not `setSurfaceSize`**, and
  /// this file used the latter until #410. `view_size.dart` has the mechanism
  /// and this file is where it was found: `FlipperRootScaffold.isWide` reads
  /// `MediaQuery.sizeOf`, which `setSurfaceSize` does not move, and 800 by
  /// 600 is wide. Every case here ran on the desktop rail, the one named for
  /// a narrow window and the layout flip included.
  ///
  /// So every case below pumped at 360x900, and the layout flip with them,
  /// is **new coverage** rather than coverage this change preserved. They
  /// pass, including through the device page's own narrow branch, which #411
  /// lives in.
  ///
  /// [diagnostics] is the switch the #415 case needs a handle on; every other
  /// case gets a fresh one it never touches.
  Future<(DeviceController, FakeFlipperClient)> pumpApp(
    WidgetTester tester,
    Size size, {
    DiagnosticsSettings? diagnostics,
    RailSettings? rail,
    PositionFeed? positions,
    bool settle = true,
  }) async {
    sizeView(tester, size);

    final (device, client) = mountedDevice();
    await tester.pumpWidget(
      QUnleashedApp(
        client: client,
        diagnostics: diagnostics ?? DiagnosticsSettings(),
        permissions: PermissionCenter(),
        positions: positions ?? PositionFeed(),
        servers: ServerSettings(),
        device: device,
        rail: rail,
      ),
    );
    if (settle) await tester.pumpAndSettle();
    return (device, client);
  }

  /// The shell's page stack — the outermost [IndexedStack], which is the one
  /// `FlipperRootScaffold` is handed as its `child`.
  ///
  /// `find.byType` walks in tree order, so `.first` is the outermost; a page
  /// with an `IndexedStack` of its own cannot be mistaken for it. Asserted on
  /// rather than assumed, because "the first one" is a fact about the tree
  /// that a layout change could quietly alter.
  IndexedStack pageStack(WidgetTester tester) {
    final stack = tester.widget<IndexedStack>(find.byType(IndexedStack).first);
    expect(
      stack.children,
      hasLength(greaterThan(4)),
      reason: 'expected the shell stack with a slot per tab, not a page',
    );
    return stack;
  }

  FlipperRootScaffold scaffoldIn(WidgetTester tester) =>
      tester.widget<FlipperRootScaffold>(find.byType(FlipperRootScaffold));

  /// [text] as the side bar draws it on a destination.
  Finder drawn(String text) => find.descendant(
    of: find.byType(FlipperRailButton),
    matching: find.text(text),
  );

  /// How many of the rail destinations handed to the scaffold are drawn as
  /// selected - not the device one, which the scaffold builds itself.
  ///
  /// `_railItem` sets `selected` from `slot == target`, so this is the rail's
  /// view of which slot is current: one, or none on the device slot and the
  /// narrow overview. It is a second witness on the same `slot` local the
  /// stack's index comes from, which is what catches
  /// `_railGroups(context, colors, _slot)`: on a wide layout with the archive
  /// slot selected, no rail destination matches it at all.
  int selectedRailItems(WidgetTester tester) =>
      scaffoldIn(tester).railGroups
          .expand((group) => group.items)
          .where((item) => item.selected)
          .length;

  /// Whether the slot the stack is showing draws anything.
  ///
  /// `_page` answers `SizedBox.shrink()` for a slot that does not belong to
  /// the current layout, so an index pointing at one is a blank pane. Asserted
  /// as the symptom rather than against a private slot constant.
  bool visibleSlotIsDrawn(WidgetTester tester) {
    final stack = pageStack(tester);
    final index = stack.index;
    expect(index, isNotNull, reason: 'the shell always selects a slot');
    return stack.children[index!] is! SizedBox;
  }

  /// The archive controller the shell built, taken back out of the tree.
  ///
  /// `_AppShellState` constructs it from `widget.client` and keeps it private,
  /// so there is no seam to reach it through - but it hands the same instance
  /// to every archive page, and the overview slot is in `_mounted` from the
  /// first frame on a narrow layout. Reading it back costs the production
  /// code nothing, which a constructor parameter added for this would not.
  ///
  /// Narrow only, and **only once the archive tab is the selected one**:
  /// `_page` blanks the overview slot when `wide`, and `find.byType` skips
  /// offstage widgets - a non-selected `IndexedStack` child is offstage, so
  /// the page is mounted but not found. Both archive cases select the tab
  /// first, which is also the situation they are about: somebody watching the
  /// archive screen while a sync runs.
  ArchiveController archiveIn(WidgetTester tester) =>
      tester.widget<ArchivePage>(find.byType(ArchivePage)).controller;

  /// The `Scaffold` the overview page's own `AnimatedBuilder` returns.
  ///
  /// Scoped to inside [ArchivePage], so the shell's own scaffold cannot be
  /// mistaken for it. Not `.first`: the page builds exactly one `Scaffold`, so
  /// a bare `tester.widget` throws the day the subtree gains a second rather
  /// than quietly taking the outer one.
  Scaffold archivePageBody(WidgetTester tester) => tester.widget<Scaffold>(
    find.descendant(
      of: find.byType(ArchivePage),
      matching: find.byType(Scaffold),
    ),
  );

  /// Puts the archive overview on screen and settles.
  ///
  /// `pumpAndSettle` is safe here only because the controller is idle: the
  /// sync bar's indeterminate `CircularProgressIndicator` is not mounted, so
  /// there is no animation to wait out. A case that put the controller into
  /// `syncing` - the one the note at the foot of this file wants - would hang
  /// instead, and `settle()` in `archive_fakes.dart` is the existing answer.
  Future<void> showArchive(WidgetTester tester) async {
    scaffoldIn(tester).onTabSelected(FlipperRootTab.archive);
    await tester.pumpAndSettle();
  }

  // The map's route is registered with no arguments, so the page finds the
  // feed through the scope: without it, a release build fails on the null
  // check the moment the map opens.
  testWidgets('the pages reach the position feed the app was given', (
    tester,
  ) async {
    final positions = PositionFeed();
    final (device, _) = await pumpApp(
      tester,
      const Size(360, 900),
      positions: positions,
    );

    final page = tester.element(find.byType(IndexedStack).first);
    expect(PositionFeedScope.of(page), same(positions));
    await closeDevice(tester, device);
  });

  testWidgets('a poll tick rebuilds the nav bar and not the page stack', (
    tester,
  ) async {
    final (device, _) = await pumpApp(tester, const Size(360, 900));

    final stackBefore = pageStack(tester);
    final labelBefore = scaffoldIn(tester).deviceLabel;

    // A notification from the scope and from nothing else - see the note on
    // `setRecovering` above. It also moves `connectionState` to `recovering`,
    // so the label the scaffold carries really does change.
    device.setRecovering(true);
    await tester.pumpAndSettle();

    // A pair, because "nothing rebuilt" also passes when the notification
    // never arrived. **The control is the label's value, not the scaffold's
    // identity.** The builder constructs a new `FlipperRootScaffold` whenever
    // it runs, so an `isNot(same(...))` control is satisfied by the plumbing
    // rather than by anything the tick achieved - the first draft used
    // identity, and hoisting `_deviceLabel(device)` out of the builder beside
    // `railGroups`, which freezes the bottom bar at whatever the state was
    // when the shell last built, passed all 33 cases. This was the only
    // assertion on that string in the suite until #413;
    // `shell_device_label_test.dart` now pins each branch of it by value, and
    // this one stays because what it is about is the *rebuild*, not the
    // string.
    expect(
      scaffoldIn(tester).deviceLabel,
      isNot(labelBefore),
      reason:
          'the label did not follow the device, so the line below would pass '
          'on a region that rebuilds and produces the same output - which is '
          'what hoisting _deviceLabel out of the builder costs',
    );
    expect(
      pageStack(tester),
      same(stackBefore),
      reason:
          'a new IndexedStack re-runs every mounted page build - which is '
          'what building it inside the ListenableBuilder costs on every tick',
    );

    await closeDevice(tester, device);
  });

  testWidgets('and the shell itself is not rebuilt by the tick', (
    tester,
  ) async {
    // The other half, asserted on its cause rather than on the same symptom:
    // `notifierOf` rather than `of`, so the subscription sits on the
    // `ListenableBuilder` and not on `_AppShellState`.
    //
    // **The witness is `railGroups`.** `_railGroups(context, colors, slot)`
    // returns a fresh list on every `_AppShellState.build`, and the builder
    // below does not call it — it closes over the result. So the same list
    // instance means the shell's own `build` did not re-run, and a new one
    // means it did, independently of the `child:` plumbing the case above
    // tests.
    //
    // The first draft compared `ListenableBuilder` instances found with
    // `find.byType(...).first`, and two mutations walked straight through it:
    // making the shell's read listening again left it green. `.first` was
    // finding a builder from the framework's own tree, above the shell and
    // never rebuilt - a case that passed for a reason it was not about.
    final (device, _) = await pumpApp(tester, const Size(360, 900));

    final groupsBefore = scaffoldIn(tester).railGroups;
    final indexBefore = pageStack(tester).index;

    device.setRecovering(true);
    await tester.pumpAndSettle();

    expect(
      scaffoldIn(tester).railGroups,
      same(groupsBefore),
      reason:
          '_AppShellState.build re-ran, which is what a listening '
          'DeviceScope.of in it costs - and it makes the ListenableBuilder '
          'under it pointless',
    );

    // **The witness has to be alive, or it proves nothing.** A `_railGroups`
    // that memoised its result would satisfy the line above forever, whatever
    // the shell did - and memoising it is a plausible next optimisation, since
    // it depends only on `colors`, `slot` and the language. So something that
    // really does
    // rebuild the shell has to move the identity. A tab tap is that something,
    // and it pins the other half of the hoist at the same time: `currentTab`
    // moved out of the builder in this change, so a tap that no longer
    // switched tabs would be the regression nothing else here would catch.
    await showArchive(tester);

    expect(
      scaffoldIn(tester).currentTab,
      FlipperRootTab.archive,
      reason: 'the tab did not switch, so the rebuild below is not a tab tap',
    );
    expect(
      scaffoldIn(tester).railGroups,
      isNot(same(groupsBefore)),
      reason:
          'railGroups is the same list after a real shell rebuild, so it '
          'cannot witness the absence of one - it has been memoised',
    );
    expect(
      pageStack(tester).index,
      isNot(equals(indexBefore)),
      reason:
          'the stack still shows the old slot, so the hoisted index is not '
          'following the selection',
    );

    await closeDevice(tester, device);
  });

  testWidgets('and the reporting switch moving does not rebuild it either', (
    tester,
  ) async {
    // The third source. `showDiagnosticsNoticeIfDue` is handed the switch from
    // the shell's post-frame callback, and `DiagnosticsScope.of` registered
    // `_AppShellState`'s own element as a dependent to deliver it - for a value
    // read once, at the first frame, to decide whether ADR 0013 §1's notice is
    // due. So every flip of the reporting switch rebuilt the page stack and the
    // rail groups. `notifierOf` reads the same object without subscribing.
    // #415.
    //
    // The witness is `railGroups`, as in the case above, and the liveness
    // check at the foot is the same one: a memoised `_railGroups` would
    // satisfy the assertion forever, whatever the shell did.
    //
    // Two mutations, both caught here: the call site back on
    // `DiagnosticsScope.of`, which is #415's own defect, and `notifierOf`
    // reimplemented with `dependOnInheritedWidgetOfExactType`, which is the
    // same defect one file inwards and would take every future caller with
    // it.
    final settings = DiagnosticsSettings();
    final (device, _) = await pumpApp(
      tester,
      const Size(360, 900),
      diagnostics: settings,
    );

    final groupsBefore = scaffoldIn(tester).railGroups;

    // **The stimulus is witnessed, not its end state**, and the first draft
    // got that wrong: it asserted `shareLogs` had the new value afterwards,
    // which `setShareLogs` also satisfies by returning at its own guard when
    // the value has not changed - notifying nothing. Under that guard the
    // identity assertion below holds for free, whatever `notifierOf` does.
    // Measured: with the same call ahead of this one and #415's own defect put
    // back, the case passed; with the counter, it fails on this line.
    //
    // The identity witness is live only because of the tab tap in the case
    // above - a memoised `_railGroups` would satisfy it forever and nothing
    // here would notice. That is this file's existing arrangement, which the
    // archive case shares and says so; do not split those cases away from
    // this one.
    var notified = 0;
    settings.addListener(() => notified++);

    // Awaited, not `unawaited`: this file's `setUp(resetFirmwareState)`
    // installs a `SharedPreferences` mock, so the write completes
    // rather than hanging - which the first draft had backwards. It notifies
    // before it writes either way, deliberately and for the reason its own doc
    // gives; awaiting is just the spelling that does not ask the reader to
    // take that on trust.
    //
    // To on, because the fixture's user has said no.
    await settings.setShareLogs(true);
    await tester.pumpAndSettle();

    expect(
      notified,
      1,
      reason: 'the switch never notified, so nothing below proves anything',
    );
    expect(
      scaffoldIn(tester).railGroups,
      same(groupsBefore),
      reason:
          '_AppShellState.build re-ran, which is what a listening '
          'DiagnosticsScope.of in its post-frame callback costs - and it '
          'costs it for the life of the widget, not until its next build',
    );

    await closeDevice(tester, device);
  });

  testWidgets('and the notice it raises moves the switch the app is holding', (
    tester,
  ) async {
    // What nothing pinned, and what #415 rewrote. `notifierOf` is a
    // non-listening read, so the loudest signal the old spelling gave - a
    // rebuild - is gone by design, and with it the only thing that said the
    // shell had reached the **scope's** object rather than any
    // `DiagnosticsSettings`. Hand the notice a throwaway one instead and every
    // case in this file, in `diagnostics_notice_test.dart` and in
    // `diagnostics_screen_test.dart` stays green.
    //
    // What that costs is the answer: **Allow** would land on an object
    // `Telemetry` does not listen to, so nothing is reported for the rest of
    // the run - and the preference is still written, so the question never
    // comes back. Found by review rather than by a failure, which is the point
    // of the case.
    //
    // `diagnostics_notice_test.dart` cannot cover this: it raises the notice
    // from a host of its own, deliberately, so the shell-to-notice wiring has
    // no coverage there by construction.
    //
    // A user who has not answered, and no animations: the ladybird above the
    // question walks until there is an answer, and `pumpAndSettle` would wait
    // for it.
    SharedPreferences.setMockInitialValues(const {});
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final settings = DiagnosticsSettings();
    final (device, _) = await pumpApp(
      tester,
      const Size(360, 900),
      diagnostics: settings,
    );

    expect(
      find.text(l10nGlobal.diagnosticsConsentTitle),
      findsOneWidget,
      reason: "the shell did not raise ADR 0013 §1's question at all",
    );
    expect(settings.consent, isNull);

    await tester.tap(find.text(l10nGlobal.diagnosticsConsentAllow));
    await tester.pumpAndSettle();

    expect(
      settings.shareLogs,
      isTrue,
      reason:
          'the notice moved a different DiagnosticsSettings - the one the '
          'shell read is not the one the app and Telemetry hold',
    );

    await closeDevice(tester, device);
  });

  // A page built again starts over: #875. The element is the witness here and
  // not the widget, which a flip is free to replace. Apps is in the same stack,
  // and is left out because it asks the catalog's server.
  testWidgets('a layout flip keeps the state of the pages both layouts have', (
    tester,
  ) async {
    const tall = Size(360, 700), wide = Size(1200, 400);
    final (device, _) = await pumpApp(tester, tall);

    scaffoldIn(tester).onTabSelected(FlipperRootTab.tools);
    await tester.pumpAndSettle();
    final tools = find.descendant(
      of: find.byType(ToolsPage),
      matching: find.byType(Scrollable),
    );
    await tester.drag(tools.first, const Offset(0, -120));
    await tester.pumpAndSettle();
    double scrolled() =>
        tester.state<ScrollableState>(tools.first).position.pixels;
    final before = scrolled();
    expect(before, greaterThan(0));

    List<Element> pages() => [
      for (final type in [DeviceTab, ToolsPage])
        tester.element(find.byType(type, skipOffstage: false)),
    ];
    final mounted = pages();

    for (final size in [wide, tall]) {
      sizeView(tester, size);
      await tester.pumpAndSettle();
      expect(
        find.byType(FlipperRailButton),
        size == wide ? findsWidgets : findsNothing,
        reason: 'the layout did change',
      );
      expect(pages(), mounted);
      expect(scrolled(), before);
    }

    await closeDevice(tester, device);
  });

  testWidgets('the visible slot survives a layout flip', (tester) async {
    // **What the hoisted locals are computed *from*.** `slot` is
    // `_visibleSlot(wide)`, not `_slot`: wide turns the archive slot into
    // favourites and narrow turns an archive-detail slot back into archive,
    // because `_page` blanks a slot that does not belong to the current
    // layout. So `index: slot` and `_railGroups(context, colors, slot)` are
    // both load-bearing, and `index: _slot` - a one-token slip the hoist newly
    // makes possible - is a blank content pane rather than a wrong tab.
    //
    // A review ran exactly that mutation against the whole suite and it was
    // green: nothing in `test/` read `IndexedStack.index`, and the liveness
    // check above only asked whether the rail list had changed. This case is
    // the net, and it asserts the symptom rather than a private slot number -
    // the pane the user is looking at is not empty.
    //
    // **And until #410 it was not a flip**, because `setSurfaceSize` left
    // `MediaQuery` at 800x600 and both sizes below read as wide. See `pumpApp`.
    final (device, _) = await pumpApp(tester, const Size(360, 900));

    await showArchive(tester);
    expect(visibleSlotIsDrawn(tester), isTrue, reason: 'blank while narrow');
    // Zero, and the narrow layout is right to show nothing: `_railGroups` has
    // no destination for the overview slot at all - the rail reaches the
    // archive through favourites, the categories and deleted, and the overview
    // is the bottom bar's entry point. So no rail item matches the current
    // slot, which is what the fallback below exists to fix.
    expect(
      selectedRailItems(tester),
      0,
      reason:
          'a rail destination matched the overview slot, so the wide '
          'fallback below is not the only thing lighting one',
    );

    sizeView(tester, const Size(1200, 800));
    await tester.pumpAndSettle();

    expect(
      visibleSlotIsDrawn(tester),
      isTrue,
      reason:
          'the archive slot is blanked on a wide layout, so the index has to '
          'fall back to favourites - a rail with an empty pane beside it',
    );
    expect(
      selectedRailItems(tester),
      1,
      reason:
          'the rail is lit from the same fallback, so no destination matches '
          'the raw slot on this layout - nothing is highlighted at all',
    );

    await closeDevice(tester, device);
  });

  testWidgets('on a wide window, where the side bar draws the label', (
    tester,
  ) async {
    // Until the side bar could show names, `FlipperRootScaffold.build` took
    // the `isWide` branch and never read `deviceLabel` at all, so on this
    // layout a tick rebuilt the scaffold for a value nothing displayed. The
    // side bar draws it now, under the device destination's name - so this
    // case has a value witness of its own, the drawn line, and the stack
    // surviving is the claim beside it.
    //
    // The case is here for the layout, not because its stack is bigger: at
    // first pump `_mounted` is {device, archive, tools} and `_page` blanks
    // the archive slot when wide, so this layout has two real pages against
    // the narrow layout's three. An earlier draft claimed the opposite.
    final (device, _) = await pumpApp(tester, const Size(1200, 800));

    final stackBefore = pageStack(tester);
    final labelBefore = scaffoldIn(tester).deviceLabel;
    expect(drawn(labelBefore), findsOneWidget);

    device.setRecovering(true);
    await tester.pumpAndSettle();

    // The same pair as the narrow case. `setRecovering` early-returns when
    // the flag already matches, so without a control this case would pass
    // having observed nothing - and read as green coverage of the layout
    // where the stack matters most.
    final labelAfter = scaffoldIn(tester).deviceLabel;
    expect(labelAfter, isNot(labelBefore));
    expect(
      drawn(labelAfter),
      findsOneWidget,
      reason: 'the side bar still says what it said before the tick',
    );
    expect(pageStack(tester), same(stackBefore));

    await closeDevice(tester, device);
  });

  testWidgets('folding the names through the scaffold is remembered, and '
      'rebuilds the bar and not the shell', (tester) async {
    // The fourth source. The rail setting is in the shell's merged listenable
    // beside the device controller and the archive's sync status, so a fold
    // redraws the scaffold - which is the whole visible effect - and nothing
    // of `_AppShellState.build`'s.
    final (device, _) = await pumpApp(tester, const Size(1200, 800));

    final groupsBefore = scaffoldIn(tester).railGroups;
    final stackBefore = pageStack(tester);
    expect(drawn(l10nGlobal.navTools), findsOneWidget);
    expect(scaffoldIn(tester).railExpanded, isTrue);

    // Through the scaffold's callback, as `showArchive` selects a tab. The
    // button's own wiring to this callback is `nav_bar_rail_test.dart`'s.
    expect(find.byTooltip(l10nGlobal.navMenuCollapse), findsOneWidget);
    scaffoldIn(tester).onRailExpandedChanged(false);
    await tester.pumpAndSettle();

    // The control: the fold reached the bar at all.
    expect(scaffoldIn(tester).railExpanded, isFalse);
    expect(
      drawn(l10nGlobal.navTools),
      findsNothing,
      reason: 'the names are still drawn after the fold',
    );
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getBool('nav.rail_expanded'),
      isFalse,
      reason: 'the fold was not written, so the next launch opens the names',
    );
    expect(
      scaffoldIn(tester).railGroups,
      same(groupsBefore),
      reason: '_AppShellState.build re-ran for a fold the bar alone draws',
    );
    expect(pageStack(tester), same(stackBefore));

    await closeDevice(tester, device);
  });

  testWidgets('a side bar folded at the last launch opens folded', (
    tester,
  ) async {
    // `main()` reads the store before the first frame and hands it through
    // `QUnleashedApp` to the shell. A link dropped on that path leaves every
    // press of the button working for the session it was made in and
    // forgotten at the next launch, which no other case starts. This holds
    // `QUnleashedApp` to the shell; `main()`'s half is the source check in
    // `rail_settings_test.dart`.
    SharedPreferences.setMockInitialValues(const {
      ...answeredNo,
      'nav.rail_expanded': false,
    });
    final rail = RailSettings();
    await rail.load();

    final (device, _) = await pumpApp(
      tester,
      const Size(1200, 800),
      rail: rail,
      settle: false,
    );

    // On the first frame, so not open and then folding.
    expect(scaffoldIn(tester).railExpanded, isFalse);
    expect(drawn(l10nGlobal.navTools), findsNothing);

    await tester.pumpAndSettle();
    await closeDevice(tester, device);
    rail.dispose();
  });

  testWidgets('an archive notification reaches the archive page and nothing '
      'else', (tester) async {
    // #410, and it is one case rather than two because every claim here is
    // that something did *not* rebuild - so without a control it would pass
    // just as well on a notification that never arrived, which is the trap
    // this file records at the device cases above.
    //
    // The control is the overview page's own body, and it earns its place
    // twice. It proves the notification reached the tree, and it answers the
    // risk the three claims create: if the pages leant on the shell's
    // `setState` to follow the controller, keeping the `IndexedStack`
    // identical would leave the archive screen stale and the saving would be
    // a bug. They do not lean on it - the four pages that take the controller
    // wrap their whole build in an `AnimatedBuilder` over it (`animation:
    // _ctrl` in the overview, `_repaint` in the three category pages) and not
    // one of them declares a `didUpdateWidget`, so nothing of theirs was ever
    // driven by its widget being replaced from above. #405 is where that came
    // from. `FileManagerPage` shares the stack but takes the client, not the
    // controller, so an archive notification never reached it either way.
    //
    // Only the overview is covered, because `archiveIn` is narrow-only and
    // the other three are the wide layout's. Their `_repaint` is exercised
    // page-level in `archive_bulk_outlives_page_test.dart` and
    // `archive_sort_page_test.dart`, so that is a composition gap rather than
    // an unguarded mechanism.
    final (device, _) = await pumpApp(tester, const Size(360, 900));
    await showArchive(tester);

    final archive = archiveIn(tester);
    final scaffoldBefore = scaffoldIn(tester);
    final groupsBefore = scaffoldBefore.railGroups;
    final stackBefore = pageStack(tester);
    final bodyBefore = archivePageBody(tester);

    // The stand-in for all forty-one of the controller's own notify sites -
    // `notifyListeners` is a public override on `ArchiveController`. Which
    // site produced it is the controller's business; what is pinned here is
    // what the shell does when one arrives.
    archive.notifyListeners();
    await tester.pumpAndSettle();

    expect(
      archivePageBody(tester),
      isNot(same(bodyBefore)),
      reason:
          'the overview page did not answer the notification on its own, so '
          'the three claims below are about a notification that arrived '
          'nowhere - and skipping the page stack would leave the archive '
          'screen drawing stale state',
    );
    expect(
      scaffoldIn(tester),
      same(scaffoldBefore),
      reason:
          'the nav bar was rebuilt for a notification it draws nothing from - '
          'the merge is listening to the whole controller rather than to its '
          'syncStatus notifier',
    );
    // Live only because of the tab tap in the second device case above: a
    // memoised `_railGroups` would satisfy this forever, and nothing in *this*
    // case would notice. Do not split that case away from this one.
    expect(
      scaffoldIn(tester).railGroups,
      same(groupsBefore),
      reason:
          '_AppShellState.build re-ran, which is what _onArchiveChanged cost '
          'on every notification',
    );
    expect(
      pageStack(tester),
      same(stackBefore),
      reason:
          'a new IndexedStack re-runs every mounted page build - four times '
          'per file a sync downloads',
    );

    await closeDevice(tester, device);
  });

  // **Three of the four witnesses this file used to be missing now exist, and
  // not here.**
  //
  // `deviceLabel` following `ArchiveController.syncStatus` is the whole reason
  // the sync status is in the merged listenable, and nothing asserted it while
  // `FakeFlipperClient` could not be connected: `_deviceLabel` reads the
  // status only in its `connected` branch, which needs
  // `DeviceController._device` non-null. `arriveWithDevice` on that fake is
  // what opened it, and `test/shell_device_label_test.dart` is where the
  // witness went - a case that holds a real sync open and reads the bar. Two
  // mutations that survived the whole suite die there now: dropping the
  // `switch (_syncStatus)`, and `_syncStatus => ArchiveSyncStatus.idle`. #413.
  //
  // **Dropping `_archiveController.syncStatus` from the merge dies there too**,
  // which was not expected: the case above asserts an archive notification
  // rebuilds *nothing* of the shell's, and a merge listening to nothing
  // archive-related satisfies that perfectly. What catches it is that the
  // label case holds the sync open, and during that hold the device
  // controller says nothing at all - so a bar that is not subscribed to the
  // status never redraws and keeps reading "connected".
  //
  // One survives, and a value witness cannot reach it: **a
  // `_syncStatusNotifier.notifyListeners()` beside the assignment in the
  // `_syncStatus` setter.** It notifies *more*, so every label and every
  // identity in both files reads exactly as it should; catching it needs the
  // status assigned the same value twice with a rebuild count across it, and
  // nothing outside the controller can assign it at all.
  //
  // **It is also worth less than #410 claimed.** That PR called the `!=`
  // dedup "the whole of three rebuilds a sync rather than eight thousand",
  // which is wrong: the saving is the narrowed subscription - the shell
  // listens to one `ValueNotifier` instead of a controller that notifies from
  // forty-one places - and the status is only assigned two or three times in
  // a sync anyway. What the dedup saves on top of that is the repeated
  // identical assignments, `idle` over `idle` on every connection event
  // being the common one. Still worth having, nothing like the headline
  // figure.
}
