// The pages that refuse back for a reason of their own, and the side bar's
// drawer out over them.
//
// A drawer closes on back through an entry on the shell's route, and the route
// asks its pages' `PopScope`s first: one refusal and every refusing page hears
// the back as its own, while the drawer stays open. Files and the three
// archive lists are mounted in the shell's stack, so on a phone held sideways
// back walked Files up a folder a press - or cleared a selection - behind an
// open drawer. `nav_bar_rail_test.dart` holds the drawer's half; this file
// holds that Files, and the frame the three archive lists share, step aside.
import 'package:flipperlib/flipperlib.dart' hide File;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/filelist/list_scaffold.dart';
import 'package:qunleashed/components/page_pop_scope.dart';
import 'package:qunleashed/pages/archive/browser/page.dart';
import 'package:qunleashed/theme/theme.dart';

import 'archive_fakes.dart';
import 'firmware_fixture.dart';

/// A device with one empty folder: enough for the browser to settle.
class _Empty with FlipperRpcFake, ArchiveRpcFake {
  @override
  List<Main> framesFor(Main request) => request.hasStorageListRequest()
      ? [Main(storageListResponse: ListResponse())]
      : const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late ValueNotifier<bool> drawerOpen;

  setUp(() => drawerOpen = ValueNotifier(false));
  tearDown(() => drawerOpen.dispose());

  /// Whether the outermost `PopScope` under [page] lets a pop through.
  bool canPop(WidgetTester tester, Type page) => (tester.widget(
    find
        .descendant(
          of: find.byType(page),
          matching: find.byWidgetPredicate((w) => w is PopScope),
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
    expect(canPop(tester, PagePopScope), isFalse);

    drawerOpen.value = true;
    await tester.pump();
    expect(canPop(tester, PagePopScope), isTrue);

    drawerOpen.value = false;
    await tester.pump();
    expect(canPop(tester, PagePopScope), isFalse);
    expect(heard, isEmpty, reason: 'nothing was popped');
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
    expect(canPop(tester, PagePopScope), isFalse);
  });

  testWidgets('Files steps aside for the drawer', (tester) async {
    final (device, _) = mountedDevice();
    await tester.pumpWidget(
      wrapWithDevice(
        DrawerOverPage(
          open: drawerOpen,
          child: FileManagerPage(client: _Empty()),
        ),
        device,
      ),
    );
    await settle(tester);
    expect(canPop(tester, FileManagerPage), isFalse, reason: 'its folders');

    drawerOpen.value = true;
    await tester.pump();
    expect(canPop(tester, FileManagerPage), isTrue);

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
      canPop(tester, ArchiveListScaffold),
      isFalse,
      reason: 'its selection',
    );

    drawerOpen.value = true;
    await tester.pump();
    expect(canPop(tester, ArchiveListScaffold), isTrue);
  });
}
