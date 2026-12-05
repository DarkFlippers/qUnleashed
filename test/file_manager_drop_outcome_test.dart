// What the file manager says after a drop that it could only partly read.
// QUNLEASHED-48.
//
// On main, a dropped item that could not be read vanished without a word, and
// a drop with nothing readable did nothing at all. The drop region now counts
// those items and hands the count over with the paths, and the page reports it
// in its one card: `QNotification.show` closes whatever card is up before it
// opens the next, so a second card about the same drop would replace the
// first.
//
// Reached through `FileDropRegion.onFiles` rather than a platform drop:
// `file_drop_region_test.dart` covers how the region gets to that call.
import 'dart:io';

import 'package:flutter/material.dart';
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

  // Not "Not connected": connecting would not make any of it readable.
  testWidgets('a drop with nothing readable says so while disconnected too', (
    tester,
  ) async {
    await openPage(tester, _OfflineFlipper());
    await drop(tester, const [], 1);

    expect(find.text(l10nGlobal.fmDropUnreadable(1)), findsOneWidget);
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

  // A path that does not exist on this side fails before anything is written
  // to the Flipper; the folder listing the upload makes first is one
  // `ListingFlipper` answers.
  testWidgets('the unreadable count is a line under a failed outcome', (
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
    expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);
  });

  // Uploaded, but not everything that was dropped: a warning, never the
  // success card.
  testWidgets('an upload that left some of the drop behind is a warning', (
    tester,
  ) async {
    final file = (await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('drop_outcome');
      addTearDown(() => dir.delete(recursive: true));
      return File('${dir.path}${Platform.pathSeparator}a.sub')
        ..writeAsStringSync('Filetype: Flipper SubGhz Key File\n');
    }))!;
    await openPage(tester, ListingFlipper());
    await drop(tester, [file.path], 1);

    final expected =
        '${l10nGlobal.fmUploaded(1)}\n${l10nGlobal.fmDropUnreadable(1)}';
    await runUntil(
      tester,
      () => find.text(expected).evaluate().isNotEmpty,
      reason: 'the upload outcome, with the unreadable line under it',
    );
    expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
  });
}
