// The pages that refuse back for a reason of their own, and the two times they
// let it through: out of sight in the shell's stack, and with the side bar's
// drawer out over them. `files_back_test.dart` has Files in the whole app.
//
// A drawer closes on back through an entry on the shell's route, and the route
// asks its pages' `PopScope`s first: one refusal and every page on it hears
// the back - the refusing ones as their own - while the drawer stays open.
// Files and the three archive lists are mounted in the shell's stack, so on a
// phone held sideways back walked Files up a folder a press - or cleared a
// selection - behind an open drawer. `nav_bar_rail_test.dart` holds the
// drawer's half; this file holds that Files, and the frame the three archive
// lists share, step aside.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/filelist/list_scaffold.dart';
import 'package:qunleashed/components/page_pop_scope.dart';
import 'package:qunleashed/pages/archive/browser/page.dart';
import 'package:qunleashed/theme/theme.dart';

import 'archive_fakes.dart';
import 'firmware_fixture.dart';

void main() {
  late ValueNotifier<bool> drawerOpen;

  setUp(() => drawerOpen = ValueNotifier(false));
  tearDown(() => drawerOpen.dispose());

  /// Whether the outermost `PopScope` under [page] lets a pop through, shown
  /// or not.
  bool canPop(WidgetTester tester, Finder page) => (tester.widget(
    find
        .descendant(
          of: page,
          matching: find.byWidgetPredicate(
            (w) => w is PopScope,
            skipOffstage: false,
          ),
          skipOffstage: false,
        )
        .first,
  ) as PopScope).canPop;

  testWidgets('a page that refuses back lets it through while a drawer is '
      'out, and refuses again once it is gone', (tester) async {
    final heard = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        home: DrawerOverPage(
          open: drawerOpen,
          child: PagePopScope(
            canPop: false,
            onPopInvokedWithResult: (didPop, _) => heard.add(didPop),
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
    expect(canPop(tester, find.byType(PagePopScope)), isFalse);

    drawerOpen.value = true;
    await tester.pump();
    expect(canPop(tester, find.byType(PagePopScope)), isTrue);

    drawerOpen.value = false;
    await tester.pump();
    expect(canPop(tester, find.byType(PagePopScope)), isFalse);
    expect(heard, isEmpty, reason: 'nothing was popped');
  });

  testWidgets('a page the stack does not show neither refuses back nor hears '
      'it, and refuses again once shown', (tester) async {
    // The shell keeps every page it has shown mounted in an `IndexedStack`,
    // and a hidden page's scope is still on the route.
    final shown = ValueNotifier(1);
    addTearDown(shown.dispose);
    final heard = <String>[];
    Widget page(String name) => PagePopScope(
      key: ValueKey(name),
      canPop: false,
      onPopInvokedWithResult: (_, _) => heard.add(name),
      child: const SizedBox.expand(),
    );
    bool letsThrough(String name) =>
        canPop(tester, find.byKey(ValueKey(name), skipOffstage: false));

    await tester.pumpWidget(
      MaterialApp(
        home: ValueListenableBuilder<int>(
          valueListenable: shown,
          builder: (_, index, _) => IndexedStack(
            index: index,
            children: [page('first'), page('second')],
          ),
        ),
      ),
    );
    expect(letsThrough('first'), isTrue, reason: 'it is out of sight');
    expect(letsThrough('second'), isFalse);

    // The page shown refuses, and the route tells every page on it.
    await tester.binding.handlePopRoute();
    expect(heard, ['second'], reason: 'the page out of sight heard it too');

    shown.value = 0;
    await tester.pump();
    expect(letsThrough('first'), isFalse, reason: 'it is shown now');
    expect(letsThrough('second'), isTrue);
  });

  testWidgets('and with no drawer above it at all, refuses as it says', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: PagePopScope(
          canPop: false,
          onPopInvokedWithResult: (_, _) {},
          child: const SizedBox.expand(),
        ),
      ),
    );
    expect(canPop(tester, find.byType(PagePopScope)), isFalse);
  });

  testWidgets('Files steps aside for the drawer', (tester) async {
    final (device, _) = mountedDevice();
    await tester.pumpWidget(
      wrapWithDevice(
        DrawerOverPage(
          open: drawerOpen,
          child: FileManagerPage(client: ListingFlipper()),
        ),
        device,
      ),
    );
    await settle(tester);
    expect(
      canPop(tester, find.byType(FileManagerPage)),
      isFalse,
      reason: 'its folders',
    );

    drawerOpen.value = true;
    await tester.pump();
    expect(canPop(tester, find.byType(FileManagerPage)), isTrue);

    await closeDevice(tester, device);
  });

  testWidgets('and so does an archive list with a selection', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
        home: DrawerOverPage(
          open: drawerOpen,
          child: ArchiveListScaffold(
            headerColor: const Color(0xFF458588),
            title: const Text('Keys'),
            toolbar: const SizedBox(height: 50),
            selection: (
              count: 2,
              allSelected: false,
              onClose: () {},
              onToggleAll: () {},
              onActions: () {},
            ),
            body: const SizedBox.expand(),
          ),
        ),
      ),
    );
    expect(
      canPop(tester, find.byType(ArchiveListScaffold)),
      isFalse,
      reason: 'its selection',
    );

    drawerOpen.value = true;
    await tester.pump();
    expect(canPop(tester, find.byType(ArchiveListScaffold)), isTrue);
  });
}
