// What the file manager says after a drop that it could only partly read.
// QUNLEASHED-48.
//
// The drop region counts the items it could not read and hands the count over
// with the paths, and the page reports it in its one card: `QNotification.show`
// closes whatever card is up before it opens the next, so a second card about
// the same drop would replace the first. Before #534 those items vanished
// without a word, and a drop with nothing readable did nothing at all.
//
// Reached through `FileDropRegion.onFiles` rather than a platform drop:
// `file_drop_region_test.dart` covers how the region gets to that call.
import 'dart:async';
import 'dart:io';

import 'package:flipperlib/flipperlib.dart'
    show FlipperRequestPriority, FlipperWriteCancelledException;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/archive/browser/page.dart';
import 'package:qunleashed/pages/archive/widgets/drop_region.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/services/localization/l10n.dart';

import 'archive_fakes.dart';
import 'documents_root_fakes.dart';
import 'firmware_fixture.dart';

/// [ListingFlipper] with the link down.
class _OfflineFlipper extends ListingFlipper {
  @override
  bool get isConnected => false;
}

/// [ListingFlipper] whose next task throws [refusal] once it is set: a
/// transfer that ends by throwing, rather than by counting a file as failed.
/// Once only, so the refresh that follows still lists.
class _RefusingFlipper extends ListingFlipper {
  Object? refusal;

  @override
  Future<T> runTask<T>(
    FlipperRequestPriority priority,
    Future<T> Function() body,
  ) {
    final error = refusal;
    if (error == null) return body();
    refusal = null;
    return Future.error(error);
  }
}

void main() {
  late DeviceController device;

  setUp(() {
    (device, _) = mountedDevice();
    // The page's drop region starts the drag and drop plugin, which first
    // asks the engine for a handle. Every other page test leaves that call
    // unanswered for good, because none of them runs real async. This file
    // does (`runUntil`), and there the call fails instead, the plugin goes on
    // to a channel the test has no handler for, and the throw lands in
    // whichever test is running - on Linux CI, every test here. Held
    // unanswered here too.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dev.irondash.engine_context'),
          (_) => Completer<Object?>().future,
        );
  });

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
    final file = File('${useTempRoot().path}${Platform.pathSeparator}a.sub')
      ..writeAsStringSync('Filetype: Flipper SubGhz Key File\n');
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

  // `_upload`'s own catch, which picked files and folders share. Before it,
  // an upload that threw was logged and the user was told nothing.
  testWidgets('an upload that throws says so, with the unreadable line', (
    tester,
  ) async {
    final client = _RefusingFlipper();
    await openPage(tester, client);
    final refusal = StateError('task refused');
    client.refusal = refusal;
    await drop(tester, const ['/dropped/a.sub'], 1);

    final expected =
        '${l10nGlobal.fmUploadFailedCount(1, '$refusal')}'
        '\n${l10nGlobal.fmDropUnreadable(1)}';
    await runUntil(
      tester,
      () => find.text(expected).evaluate().isNotEmpty,
      reason: 'the failure, with the unreadable line under it',
    );
  });

  testWidgets('a cancelled upload keeps the unreadable line', (tester) async {
    final client = _RefusingFlipper();
    await openPage(tester, client);
    client.refusal = FlipperWriteCancelledException('/ext/a.sub');
    await drop(tester, const ['/dropped/a.sub'], 1);

    final expected =
        '${l10nGlobal.fmTransferCancelled}'
        '\n${l10nGlobal.fmDropUnreadable(1)}';
    await runUntil(
      tester,
      () => find.text(expected).evaluate().isNotEmpty,
      reason: 'the cancel, with the unreadable line under it',
    );
    expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
  });
}
