// What the file manager says after a drop that it could only partly read.
// QUNLEASHED-48.
//
// `QNotification.show` closes whatever card is up before it opens the next,
// so two messages about one drop leave only the second on screen. The drop
// region used to announce unreadable files on its own, after handing the rest
// to the page: with the Flipper disconnected, "Not connected" was replaced at
// once by "A dropped file could not be read, so it was not uploaded" - which
// reads as though the other files went up. The count now travels with the
// paths, and the page says it once, inside its own outcome.
//
// Reached through `FileDropRegion.onFiles` rather than a platform drop:
// `file_drop_region_test.dart` covers how the region gets to that call.
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/archive/browser/page.dart';
import 'package:qunleashed/pages/archive/widgets/drop_region.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/services/localization/l10n.dart';

import 'archive_fakes.dart';
import 'firmware_fixture.dart';

/// [ListingFlipper] with the link down.
class _OfflineFlipper extends ListingFlipper {
  @override
  bool get isConnected => false;
}

void main() {
  late DeviceController device;

  setUp(() => (device, _) = mountedDevice());

  Future<void> openPage(WidgetTester tester, ListingFlipper client) async {
    await tester.pumpWidget(
      wrapWithDevice(FileManagerPage(client: client), device),
    );
    await tester.pumpAndSettle();
  }

  Future<void> drop(
    WidgetTester tester,
    List<String> paths,
    int unreadable,
  ) async {
    tester
        .widget<FileDropRegion>(find.byType(FileDropRegion))
        .onFiles(paths, unreadable);
    await tester.pump();
  }

  testWidgets('a drop with nothing readable says so', (tester) async {
    await openPage(tester, ListingFlipper());
    await drop(tester, const [], 2);

    expect(find.text(l10nGlobal.fmDropUnreadable(2)), findsOneWidget);
  });

  testWidgets('a drop while disconnected says that, and only that', (
    tester,
  ) async {
    await openPage(tester, _OfflineFlipper());
    // The offline page says it in its body already; the drop adds the card.
    final before = find.text(l10nGlobal.fmNotConnected).evaluate().length;
    await drop(tester, const ['/dropped/a.sub'], 1);

    expect(find.text(l10nGlobal.fmNotConnected), findsNWidgets(before + 1));
    expect(find.textContaining(l10nGlobal.fmDropUnreadable(1)), findsNothing);
  });

  // A path that does not exist on this side is the one upload outcome that
  // needs no device traffic: it fails before anything is written.
  testWidgets('the unreadable count is a line under the upload outcome', (
    tester,
  ) async {
    const missing = '/dropped/gone.sub';
    await openPage(tester, ListingFlipper());
    await drop(tester, const [missing], 1);

    final expected =
        '${l10nGlobal.fmUploadFailedCount(1, l10nGlobal.fmLocalNotFound(missing))}'
        '\n${l10nGlobal.fmDropUnreadable(1)}';
    await runUntil(
      tester,
      () => find.text(expected).evaluate().isNotEmpty,
      reason: 'the upload outcome, with the unreadable line under it',
    );
  });
}
