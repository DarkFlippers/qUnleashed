import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:flipperlib/flipperlib.dart' hide File;
import 'package:flipperlib/flipperlib.dart' as fl show File;
// Not exported by the package root, and `FlipperClient` declares `transport`,
// so this mixin has to name the type to answer it.
import 'package:flipperlib/src/transport/transport.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// `runUntil` moved to `pump_until.dart` in #514, so a test outside the
// archive can have it without pulling flipperlib and the archive
// controllers in with it. Re-exported because three files import this one
// for nothing else.
export 'pump_until.dart' show runUntil;

import 'package:protobuf/protobuf.dart' show GeneratedMessage;
import 'package:qunleashed/pages/archive/overview/controller.dart';
import 'package:qunleashed/services/archive/sort_settings.dart';
import 'package:qunleashed/services/archive/storage.dart';
import 'package:qunleashed/services/storage/paths.dart';
import 'package:qunleashed/theme/theme.dart';

import 'fake_device.dart';
import 'view_size.dart';

/// The RPC plumbing a fake Flipper needs, so only the answers differ.
///
/// Shared rather than copied, for the reason `fake_app_client.dart`'s header
/// gives about its own subject: the app reaches the device through
/// `storageList`, `storageReadChunked` and their like, which are
/// `extension ... on FlipperClient` and resolved **statically** - so declaring
/// them on a fake does nothing and every test has to fake `callRpcFrames` and
/// `callRpc` underneath them instead. That is ~90 lines of identical
/// boilerplate, and a copy that leaves one member out answers with a
/// `NoSuchMethodError` in place of the failure its test set up. #267.
///
/// **No opinion about the connection**, which is what separates it from
/// [ArchiveRpcFake]: a link that is up is in RPC mode and ready, but whether
/// one is, the fake says. #413.
///
/// A class that mixes this in implements [framesFor]; one that mixes in this
/// alone also has to answer `isConnected`, `connectionStream`,
/// `deviceInfoUpdates` and the two name reads. It can still declare any
/// member here and its own wins. It also needs a `noSuchMethod`, which is
/// what lets the rest of `FlipperClient` go unimplemented; the fakes here
/// declare their own, though a mixin can supply one, as `LinkFeedFake` in
/// `link_fixture.dart` does.
mixin FlipperRpcFake implements FlipperClient {
  /// Suspends the write until it is completed, when a fake sets one.
  ///
  /// Opt-in: null is "answer the write at once", which is what every fake here
  /// did before this existed. [callRpcFramesMulti] is the seam for it because
  /// it is the one `storageWriteChunked` sends through - CLAUDE.md's rule that
  /// the client's API is extensions over a small core is what makes it the
  /// only one - so a test about something outliving an upload or a restore
  /// holds it here and nowhere else.
  Completer<void>? writeGate;

  /// Thrown from the write once [writeGate] is let go, when a fake sets one.
  ///
  /// [LinkDropped] is the stand-in to reach for: [isLinkDropError] answers
  /// false for it unless a fake says otherwise, so the operation does not
  /// retry and the throw lands in the caller's own catch.
  Object? writeFailure;

  /// Called as each write starts, before [writeGate] or [writeFailure] -
  /// for a case that has to act at a particular write, such as cancelling
  /// the batch at its second file.
  void Function()? onWrite;

  /// How many writes have been started, and how many have returned or thrown.
  ///
  /// Worth asserting in any case that gates one: a gate nothing reaches, or a
  /// continuation that never ran, would make the case pass against any code -
  /// which is why these are read-only. A case that could write
  /// `client.writeStarted = true` could satisfy its own `runUntil` and pass
  /// against anything, and that is the failure CLAUDE.md warns about by name.
  ///
  /// Counts rather than flags behind the two getters, so the day a case has
  /// to tell one write from another the number is already there. Both getters
  /// read "any write", which is the honest reading of a count above zero.
  int _started = 0;
  int _settled = 0;

  bool get writeStarted => _started > 0;
  bool get writeSettled => _settled > 0;

  /// The frames a request is answered with, or a throw for a request that
  /// fails. The one thing each fake decides for itself.
  ///
  /// A fake that holds an answer back, or never gives one, returns a future.
  FutureOr<List<Main>> framesFor(Main request);

  /// Called with each request before it is answered, for a fake that records
  /// the limit or the priority it came with.
  void noteRequest(
    Main request,
    Duration timeout,
    FlipperRequestPriority priority,
  ) {}

  @override
  bool get isRpcReady => isConnected;

  @override
  FlipperMode get mode => FlipperMode.rpc;

  /// Read off the client by `storageWriteChunked` to size its frames, so any
  /// fake on an upload path has to answer it. Null is what every archive fake
  /// answered by hand before this moved here.
  @override
  Transport? get transport => null;

  /// False unless a fake says otherwise - `archive_sync_link_drop_test.dart`
  /// and `archive_offline_actions_test.dart` do, and a declaration on the
  /// class wins over this.
  @override
  bool isLinkDropError(Object e) => false;

  /// Read by the chunked read and write after a link drop, for how long to
  /// wait for the session to come back - so any fake whose [isLinkDropError]
  /// says yes has to answer it. flipperlib's own default.
  @override
  Duration reconnectTimeout = const Duration(seconds: 90);

  /// Whatever [isConnected] says, which is the honest answer for a fake that
  /// has one: a fake with a dead link that forgot to override this would
  /// otherwise be told the link came back, and pass for that reason.
  ///
  /// What waits only after a link drop - flipperlib's own restart of a
  /// chunked read or write (`client/api/storage.dart`), for one - stays
  /// dormant here because [isLinkDropError] above answers false; a fake that
  /// says yes wakes it.
  @override
  Future<bool> waitForRpcSession(Duration timeout) async => isConnected;

  /// Straight through: the real one binds the session and is not a queue, so a
  /// fake that held the second task back would hide what a double tap does.
  @override
  Future<T> runTask<T>(
    FlipperRequestPriority priority,
    Future<T> Function() body,
  ) => body();

  /// Pumps the sender once and answers nothing: the write path calls it, and
  /// no test asserts on the frames it sends back.
  ///
  /// [writeGate] and [writeFailure] are the two things a fake can change about
  /// that, and both are null by default.
  @override
  Future<List<Main>> callRpcFramesMulti(
    Future<void> Function(Future<void> Function(Main frame) sendFrame) send, {
    Duration timeout = const Duration(seconds: 60),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
  }) async {
    _started++;
    onWrite?.call();
    try {
      await writeGate?.future;
      final failure = writeFailure;
      if (failure != null) throw failure;
      await send((_) async {});
      return const [];
    } finally {
      _settled++;
    }
  }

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
    noteRequest(request, timeout, priority);
    final frames = await framesFor(request);
    for (final frame in frames) {
      onFrame?.call(frame);
    }
    return retainFrames ? frames : const [];
  }

  /// Through [callRpcFrames], as in the real client, so a fake that records or
  /// holds requests does it there, once for both.
  @override
  Future<FlipperRpcBatch<T>> callRpc<T extends GeneratedMessage>(
    Main request,
    T? Function(Main frame) pick, {
    Duration timeout = const Duration(seconds: 8),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
    void Function(Main frame)? onFrame,
  }) async {
    final frames = await callRpcFrames(
      request,
      timeout: timeout,
      priority: priority,
      onFrame: onFrame,
    );
    return FlipperRpcBatch<T>(
      commandId: request.commandId,
      request: request,
      frames: frames,
      items: [for (final frame in frames) ?pick(frame)],
    );
  }
}

/// [FlipperRpcFake] over a link that is up and never moves.
///
/// What most archive tests want: the controller is the subject, the device is
/// scenery, and a link that could go down would only be a second thing to
/// arrange. Not all - `archive_offline_actions_test.dart` declares a mutable
/// `isConnected` over this and moves it, which works because a class member
/// wins over a mixin's. A fake that wants the link to arrive and depart as a
/// *connection event* uses [FakeFlipperClient] instead.
///
/// The two halves were one mixin until #413 wanted the plumbing without the
/// opinion, which is why a fake applies both by name.
mixin ArchiveRpcFake on FlipperRpcFake {
  final _connection = StreamController<FlipperConnectionState>.broadcast();
  final _info = StreamController<Map<String, String>>.broadcast();

  /// Tells whoever listens that the link came or went, for a fake that moves
  /// [isConnected].
  void announceLink() => _connection.add(
    FlipperConnectionState(
      mode: mode,
      device: flipperDevice(archiveTestDevice, archiveTestDevice),
      connected: isConnected,
      event: isConnected
          ? FlipperConnectionEvent.connected
          : FlipperConnectionEvent.disconnected,
    ),
  );

  Future<void> close() async {
    await _connection.close();
    await _info.close();
  }

  /// `initialize()` subscribes to both before its first refresh. Broadcast, and
  /// pushed to by [announceLink] alone: a stream that ended would report
  /// `hasListener` false to anything that looks, and `connectionStream` is
  /// documented as a broadcast stream an error does not end.
  @override
  Stream<FlipperConnectionState> get connectionStream => _connection.stream;

  @override
  Stream<Map<String, String>> get deviceInfoUpdates => _info.stream;

  @override
  bool get isConnected => true;

  /// The Flipper a transfer is bound to, alive exactly while [isConnected]
  /// says so - a fake that takes the link down by overriding that takes the
  /// binding with it. The file manager asks it after a failed file whether
  /// the rest of the batch can still go anywhere (#615).
  @override
  FlipperSessionBinding bindCurrentSession() => isConnected
      ? FlipperSessionBinding.to(
          flipperDevice(archiveTestDevice, archiveTestDevice),
        )
      : const FlipperSessionBinding.unbound();

  @override
  String? getName() => archiveTestDevice;

  @override
  Future<String> awaitName() async => archiveTestDevice;
}

/// The device name every archive fake answers with, and the folder the tests'
/// local files land in.
const String archiveTestDevice = 'TestFlipper';

/// A link that died, as the app's own classifier recognises it.
///
/// A stand-in for `FlipperTransportError` and the `StateError` spellings
/// `FlipperClient.isLinkDropError` matches: a fake overrides that to test for
/// this type, so the real substring list is not duplicated into a test. Shared
/// because the read and the write halves of the same link-drop restart policy
/// are tested in different files and should not disagree about what a drop is.
class LinkDropped implements Exception {
  @override
  String toString() => 'Bad state: Disconnected';
}

fl.File dir(String name) => fl.File(name: name, type: File_FileType.DIR);

fl.File tag(String name, {int size = 64}) =>
    fl.File(name: name, type: File_FileType.FILE, size: size);

/// The frame a listing of [path] in [tree] answers with, or an empty folder.
///
/// Shared for the reason [ListingFlipper]'s own comment gives about itself:
/// what shape a `storageList` answer has is a submodule's business, and three
/// fakes had written this expression out character for character. The walk
/// through the tree is each fake's own - they interpose differently, throwing
/// for a refused path or recording what was asked - but the frame at the end
/// of it is not.
Main listingOf(Map<String, List<fl.File>> tree, String path) => Main(
  storageListResponse: ListResponse()..file.addAll(tree[path] ?? const []),
);

/// The frame a read answers with, carrying [body] as its bytes.
Main contentsOf(String body) => Main(
  storageReadResponse: ReadResponse(file: fl.File(data: utf8.encode(body))),
);

/// A device whose storage holds one file, `notes.txt`, and nothing else.
///
/// Enough to mount `FileManagerPage` and see that it is still standing, which
/// is what the two pick tests need it for - `unguarded_pick_test.dart` for a
/// refused pick and `dropped_pick_test.dart` for one that came back empty.
///
/// Shared at the second file rather than the third, which is not what
/// `ratchet.dart`'s rule says and is not that rule's subject either: it is
/// about extracting a *predicate* two ratchets happen to agree on today, where
/// pulling it out early fixes the wrong shape. This is a fixture, and two
/// copies of a fake whose `framesFor` has to match a submodule's signatures
/// drift silently - which is the argument the mixin above it was extracted on.
class ListingFlipper with FlipperRpcFake, ArchiveRpcFake {
  @override
  List<Main> framesFor(Main request) => request.hasStorageListRequest()
      ? [Main(storageListResponse: ListResponse()..file.add(tag('notes.txt')))]
      : const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A device holding a folder, `badusb`, and a file, `notes.txt`: a selection
/// of "all of them" is more than one row, and the folder is a row a long press
/// selects.
///
/// The folder, and not the file, because a *file* row is wrapped in
/// `FileDragSource`, whose `DraggableWidget` takes the long press for a drag,
/// while `_dragSource` returns a directory's row unwrapped.
/// `archive_bulk_outlives_page_test.dart` lands on the same side of it by
/// accident - a deleted key is not `inLocal`, so `ArchiveKeyDragSource` hands
/// its child straight back - and `archive_selection_filter_test.dart`, whose
/// rows *are* draggable, has to go through the mixin instead.
///
/// The file is there for the layout too: with the folder alone, the browser's
/// list overflows by a few pixels in the test font.
class FolderAndFileFlipper with FlipperRpcFake, ArchiveRpcFake {
  @override
  List<Main> framesFor(Main request) {
    if (request.hasStorageStatRequest()) {
      throw FlipperRpcStorageNotExistException(request);
    }
    return request.hasStorageListRequest()
        ? [
            Main(
              storageListResponse: ListResponse()
                ..file.addAll([dir('badusb'), tag('notes.txt')]),
            ),
          ]
        : const [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Bounded pumps, for a page `pumpAndSettle` does not return on.
///
/// Every archive page keeps the sync bar's animation ticking, so a settle
/// waits out the suite's timeout instead of returning. One pump for the frame
/// and one for the toolbars' animation is what the files doing this by hand
/// had each arrived at.
///
/// The `DeviceScope` poll above the page used to be named here as a second
/// source. Its timer still runs, but no archive page depends on the scope
/// since #344, so it no longer rebuilds one.
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

/// What [mountArchivePage] built, for a case that has to reach past the page.
///
/// No storage: [mountArchivePage] hands that to `seed`, which is the only
/// thing that wants it.
typedef MountedArchive = ({
  ArchiveController controller,
  ArchiveSortSettings sortSettings,
});

/// The archive's storage with its root resolved, the device folder wiped and
/// the device name written, ready for a test to put its local files in.
Future<ArchiveStorage> freshArchiveStorage() async {
  final storage = ArchiveStorage();
  await storage.resolveRootDir();
  final device = storage.deviceDir(archiveTestDevice);
  if (device.existsSync()) device.deleteSync(recursive: true);
  await storage.writeLastDeviceName(archiveTestDevice);
  return storage;
}

/// Brings up an archive controller over [client] and pumps [page] on it.
///
/// Written out by hand, with small differences, in every archive test that
/// pumped a page (#376). [freshArchiveStorage] is the disk half alone, still
/// hand-written in `archive_partial_walk_test.dart` and
/// `archive_sync_link_drop_test.dart`. This function runs inside [WidgetTester.runAsync]
/// for the reason [runUntil] gives, and a test that skips that hangs at
/// `initialize()` until the timeout rather than failing.
///
/// [seed] is what each case differs in: it is handed the storage with the root
/// resolved, the device folder wiped and the device name written, so it can
/// write the local files or favourites the page is supposed to show. The
/// controller is built after it returns, so anything seeded is there for the
/// first refresh.
///
/// The controller, the settings and [client] are closed from `addTearDown`;
/// the window is sized and restored the same way. `SharedPreferences`
/// stays with the caller - the sort settings read it, and whether a case wants
/// mock values or not is the case's business.
Future<MountedArchive> mountArchivePage(
  WidgetTester tester, {
  required ArchiveRpcFake client,
  required Widget Function(
    ArchiveController controller,
    ArchiveSortSettings sortSettings,
  )
  page,
  Future<void> Function(ArchiveStorage storage)? seed,
}) async {
  final settings = ArchiveSortSettings();
  late ArchiveController controller;
  await tester.runAsync(() async {
    final storage = await freshArchiveStorage();
    await seed?.call(storage);
    controller = ArchiveController(client: client, storage: storage);
    await controller.initialize();
    await settings.load();
  });

  addTearDown(() async {
    controller.dispose();
    settings.dispose();
    await client.close();
  });

  // **Nothing in the tree moved when this stopped being `setSurfaceSize`**,
  // which is worth saying because it is not true of every file #414 touched.
  // The pages behind this helper - `CategoryPage`, `FavoritesPage`,
  // `DeletedPage` - read no `MediaQuery` at all, so 900x1200 was already the
  // only size that reached them; what changed is that the query agrees with
  // it now.
  //
  // The orientation reader in this feature is `FileManagerPage`'s
  // (`archive/browser/page.dart`, where `if (!portrait)` drops the refresh
  // button), and no caller of this helper mounts that page. The files that do
  // are elsewhere and mostly unsized, and nothing in `test/` asserts that
  // button in either orientation.
  sizeView(tester, const Size(900, 1200));
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
      home: page(controller, settings),
    ),
  );
  await settle(tester);
  return (controller: controller, sortSettings: settings);
}

/// Points `ArchiveStorage` at a fresh temp directory for the file, and
/// answers the `path_provider` call the pre-Devices migration makes.
///
/// Registers its own `setUpAll`/`tearDownAll`, so a file calls it once at the
/// top of `main()`. `ArchiveStorage` caches its root in a static, which is
/// why the root is per file rather than per case; rebuild the device folder
/// in `setUp` if cases must not see each other's files.
///
/// Shared for the reason this file exists at all: the same twenty lines, down
/// to the comment explaining the mock, were in three test files. The
/// migration runs at the top of every refresh and asks `path_provider` where
/// the old folders were - unanswered it throws, and the whole refresh ends in
/// the catch below it, which reads as an empty archive rather than an error.
io.Directory useTempArchiveRoot(String prefix) {
  final root = io.Directory.systemTemp.createTempSync(prefix);
  setUpAll(() {
    debugUseDocumentsRoot(root);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => '${root.path}${io.Platform.pathSeparator}legacy',
        );
  });
  tearDownAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    debugUseDocumentsRoot(null);
    if (root.existsSync()) root.deleteSync(recursive: true);
  });
  return root;
}

/// Keeps the drag and drop plugin from starting, for a page test that runs real
/// async ([runUntil]).
///
/// The page's drop region starts the plugin, which first asks the engine for a
/// handle. A page test without real async leaves that call unanswered for good.
/// With it the call fails, the plugin goes on to a channel the test has no
/// handler for, and the throw lands in whichever test is running, as it did on
/// Linux CI. Held unanswered here.
void holdDragAndDropPlugin() => TestDefaultBinaryMessengerBinding
    .instance
    .defaultBinaryMessenger
    .setMockMethodCallHandler(
      const MethodChannel('dev.irondash.engine_context'),
      (_) => Completer<Object?>().future,
    );
