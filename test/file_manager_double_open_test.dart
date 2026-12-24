import 'dart:async';

import 'package:flipperlib/flipperlib.dart' hide DateTime, File;
import 'package:flipperlib/flipperlib.dart' as fl show File;
// Not exported by the package root, and storageWriteChunked reads it off the
// client to size its frames, so a fake has to answer it by name.
import 'package:flipperlib/src/transport/transport.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:protobuf/protobuf.dart' show GeneratedMessage;
import 'package:qunleashed/components/navigation.dart';
import 'package:qunleashed/pages/archive/browser/page.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';

import 'firmware_fixture.dart';

/// Opening the same file twice in one gesture.
///
/// Opening a file downloads it and *then* pushes a route, and neither step
/// cared that the last tap was still running - so on a desktop, where a double
/// click is one gesture, a heavy file was fetched twice over and two identical
/// viewers ended up stacked on the navigator, each to be dismissed separately
/// (#244).
///
/// The read is parked rather than answered: that is the whole window the bug
/// lived in, and it also keeps `storageReadChunked` from reaching disk, so no
/// path_provider stub is needed.
class _ParkedStorage implements FlipperClient {
  /// One read per file the page actually fetched.
  int reads = 0;

  final _listing = <String, List<fl.File>>{
    '/ext': [
      fl.File(name: 'notes.txt', type: File_FileType.FILE, size: 16),
      fl.File(name: 'other.txt', type: File_FileType.FILE, size: 16),
    ],
    '/ext/lfrfid': [
      fl.File(name: 'badge.t5577', type: File_FileType.FILE, size: 400),
      fl.File(name: 'card.rfid', type: File_FileType.FILE, size: 80),
    ],
    '/ext/nfc/assets': [
      fl.File(
        name: 'mf_classic_dict_user.nfc',
        type: File_FileType.FILE,
        size: 26,
      ),
      fl.File(
        name: 'mf_classic_dict_user.nfc.bak',
        type: File_FileType.FILE,
        size: 26,
      ),
    ],
  };

  @override
  bool get isConnected => true;

  @override
  bool get isRpcReady => true;

  @override
  FlipperMode get mode => FlipperMode.rpc;

  @override
  Transport? get transport => null;

  @override
  bool isLinkDropError(Object e) => false;

  /// Straight through, not serialised: a queue of its own would make the
  /// assertions below pass on the second read being *queued* rather than on it
  /// never being started.
  @override
  Future<T> runTask<T>(
    FlipperRequestPriority priority,
    Future<T> Function() body,
  ) => body();

  @override
  Future<List<Main>> callRpcFrames(
    Main request, {
    Duration timeout = const Duration(seconds: 8),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
    void Function(Main frame)? onFrame,
    void Function()? onSent,
    bool retainFrames = true,
    bool interleavable = false,
    bool pipelined = true,
  }) async {
    if (request.hasStorageListRequest()) {
      return [
        Main(
          storageListResponse: ListResponse()
            ..file.addAll(
              _listing[request.storageListRequest.path] ?? const [],
            ),
        ),
      ];
    }
    if (request.hasStorageReadRequest()) {
      reads++;
      // Never answers. A download in flight is the state the guard exists for.
      return Completer<List<Main>>().future;
    }
    return const [];
  }

  @override
  Future<List<Main>> callRpcFramesMulti(
    Future<void> Function(Future<void> Function(Main frame) sendFrame) send, {
    Duration timeout = const Duration(seconds: 8),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
    void Function(Main frame)? onFrame,
    bool retainFrames = true,
    bool interleavable = false,
  }) async {
    await send((_) async {});
    return const [];
  }

  @override
  Future<FlipperRpcBatch<T>> callRpc<T extends GeneratedMessage>(
    Main request,
    T? Function(Main frame) pick, {
    Duration timeout = const Duration(seconds: 8),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
    void Function(Main frame)? onFrame,
  }) async {
    final frames = await callRpcFrames(request);
    final items = <T>[];
    for (final frame in frames) {
      onFrame?.call(frame);
      final picked = pick(frame);
      if (picked != null) items.add(picked);
    }
    return FlipperRpcBatch<T>(
      commandId: 0,
      request: request,
      frames: frames,
      items: items,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('opening a file in the file manager', () {
    late DeviceController device;
    late _ParkedStorage storage;

    setUp(() {
      (device, _) = mountedDevice();
      storage = _ParkedStorage();
    });

    Future<void> openBrowser(WidgetTester tester) async {
      await tester.pumpWidget(
        wrapWithDevice(FileManagerPage(client: storage), device),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('twice in one gesture downloads it once', (tester) async {
      await openBrowser(tester);

      // One desktop double click.
      await tester.tap(find.text('notes.txt'));
      await tester.tap(find.text('notes.txt'));
      await tester.pump();

      expect(
        storage.reads,
        1,
        reason: 'the second click must not start a second download',
      );
    });

    // The reason the guard is a Set keyed on the path and not a bool. A flag
    // would make this read 1: the user taps a large file, waits, taps a small
    // one, and nothing at all happens - a worse bug than the one being fixed,
    // and the one the comment on `_opening` argues against.
    testWidgets('does not block a different file', (tester) async {
      await openBrowser(tester);

      await tester.tap(find.text('notes.txt'));
      await tester.pump();
      await tester.tap(find.text('other.txt'));
      await tester.pump();

      expect(storage.reads, 2, reason: 'a different file is a legitimate open');
    });

    // Both doors. Edit in the row's actions repeated the same dispatch inline
    // and never touched `_opening`, so the invariant held on the row tap and
    // not here: open the actions of a large file, tap Edit, then tap the row -
    // two downloads and two stacked editors, from one page, with the guard in
    // place.
    testWidgets('once from the row menu, not again from the row', (
      tester,
    ) async {
      await openBrowser(tester);

      // The menu's Edit is the sheet's: both are built from one list.
      await tester.tap(find.text('notes.txt'), buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();

      expect(storage.reads, 1, reason: 'Edit starts the download');

      await tester.tap(find.text('notes.txt'));
      await tester.pump();

      expect(
        storage.reads,
        1,
        reason: 'and the row cannot start a second one behind it',
      );
    });
    testWidgets('a key dictionary opens in its editor, not as text', (
      tester,
    ) async {
      KeyDictionaryArgs? opened;
      registerRoute(AppRoute.keyDictionary, (_, args) {
        opened = args as KeyDictionaryArgs;
        return const Scaffold(body: Text('dictionary editor'));
      });
      await tester.pumpWidget(
        wrapWithDevice(
          FileManagerPage(client: storage, initialPath: '/ext/nfc/assets'),
          device,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('mf_classic_dict_user.nfc'));
      await tester.pumpAndSettle();

      expect(find.text('dictionary editor'), findsOneWidget);
      expect(opened?.remotePath, '/ext/nfc/assets/mf_classic_dict_user.nfc');
      expect(opened?.client, same(storage));
      expect(storage.reads, 0, reason: 'the editor reads it, not Files');
    });

    testWidgets('the copy beside a dictionary is still text', (tester) async {
      registerRoute(
        AppRoute.keyDictionary,
        (_, _) => const Scaffold(body: Text('dictionary editor')),
      );
      await tester.pumpWidget(
        wrapWithDevice(
          FileManagerPage(client: storage, initialPath: '/ext/nfc/assets'),
          device,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('mf_classic_dict_user.nfc.bak'));
      await tester.pump();

      expect(find.text('dictionary editor'), findsNothing);
      expect(storage.reads, 1, reason: 'downloaded for the text editor');
    });
  });

  // Not about opening twice: here for the fake above, which already lists a
  // folder. A T5577 dump is opened in the T5577 app, so its menu offers that
  // in place of Emulate - and a card beside it is still emulated.
  group('the row menu in the 125 kHz folder', () {
    late DeviceController device;
    late _ParkedStorage storage;

    setUp(() {
      (device, _) = mountedDevice();
      storage = _ParkedStorage();
    });

    Future<void> openMenuOn(WidgetTester tester, String name) async {
      await tester.pumpWidget(
        wrapWithDevice(
          FileManagerPage(client: storage, initialPath: '/ext/lfrfid'),
          device,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(name), buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
    }

    testWidgets('offers to open a T5577 dump on the Flipper', (tester) async {
      await openMenuOn(tester, 'badge.t5577');

      expect(find.text('Open on Flipper'), findsOneWidget);
      expect(find.text('Emulate'), findsNothing);
    });

    testWidgets('offers to emulate the card beside it', (tester) async {
      await openMenuOn(tester, 'card.rfid');

      expect(find.text('Emulate'), findsOneWidget);
      expect(find.text('Open on Flipper'), findsNothing);
    });
  });
}
