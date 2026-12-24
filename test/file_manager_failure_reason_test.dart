import 'dart:async';
import 'dart:io' as io;

import 'package:flipperlib/flipperlib.dart' hide File;
import 'package:flipperlib/flipperlib.dart' as fl show File;
// Not exported by the package root, and storageWriteChunked reads it off the
// client to size its frames, so a fake has to answer it by name.
import 'package:flipperlib/src/transport/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:protobuf/protobuf.dart' show GeneratedMessage;
import 'package:qunleashed/pages/archive/browser/controller.dart';
import 'package:qunleashed/services/flipper_activity.dart';
import 'package:qunleashed/services/localization/l10n.dart';

import 'archive_fakes.dart' show listingOf, tag;
import 'documents_root_fakes.dart' show useTempRoot;
import 'fake_device.dart';

/// Why an operation in the file manager failed, and how long that survives.
///
/// Every operation here already returns a bool, and the page already shows a
/// toast for it - "Delete failed", "Rename failed". What the toast could not
/// carry was the reason, because the only field holding it was `error`, and
/// `refresh()` nulls that. A refresh is the first thing that follows an
/// operation, so the page read the field after the one call guaranteed to
/// have emptied it. #110.
class _RefusingFlipper implements FlipperClient {
  /// Raised instead of answering anything but a listing, when set.
  Object? refuses;

  /// Raised instead of answering a listing, when set.
  Object? listRefuses;

  /// Runs as a write reaches the Flipper, refused or not - the one moment a
  /// case can read what the app thinks is in flight.
  void Function()? onWrite;

  @override
  bool get isConnected => true;

  /// Whether the Flipper a transfer is bound to is still there.
  bool alive = true;

  /// Whether, not being there, it is on its way back - an automatic
  /// reconnect.
  bool connecting = false;

  /// Loses the link: everything but a listing fails, and the Flipper is on
  /// its way back - or, unless [reconnecting], gone.
  void drop({bool reconnecting = true}) {
    refuses = _dropped;
    alive = false;
    connecting = reconnecting;
  }

  /// What [drop] fails requests with.
  final Object _dropped = StateError('Bad state: No active transport');

  /// The Flipper is back, refusing nothing.
  void restore() {
    alive = true;
    connecting = false;
    refuses = null;
  }

  /// Whether the failure [drop] leaves - that one, and no other refusal - is
  /// one flipperlib takes for a link drop, and waits out. Off, its chunked
  /// read and write rethrow it at once, which leaves the batch's own half to
  /// test.
  bool dropIsLinkDrop = false;

  @override
  FlipperSessionBinding bindCurrentSession() => alive || connecting
      ? FlipperSessionBinding.to(
          flipperDevice('A', 'Flipper'),
          connecting: !alive,
        )
      : const FlipperSessionBinding.unbound();

  /// What a listing of each folder answers with; an empty folder otherwise.
  Map<String, List<fl.File>> tree = {};

  /// Paths a delete was asked for, refused or not.
  final deletes = <String>[];

  /// Runs as a delete reaches the Flipper, before it is answered.
  void Function()? onDelete;

  /// Reads asked for, refused or not.
  var reads = 0;

  /// Runs as a read reaches the Flipper, refused or not.
  void Function()? onRead;

  /// The timeout of every wait for the session, in order: flipperlib's, from
  /// inside a chunked read or write, and a move's delete.
  final waits = <Duration>[];

  /// What a wait for the session answers: that the Flipper did not come back,
  /// unless a case says otherwise.
  Future<bool> Function() waitAnswer = () async => false;

  /// A wait for the session finds the Flipper back.
  void comesBackOnWait() => waitAnswer = () async {
    restore();
    return true;
  };

  /// A wait for the session runs [cancel], and never answers.
  void cancelsOnWait(void Function() cancel) => waitAnswer = () {
    cancel();
    return Completer<bool>().future;
  };

  @override
  Future<bool> waitForRpcSession(Duration timeout) {
    waits.add(timeout);
    return waitAnswer();
  }

  /// Read after a link drop, for how long to wait for the session: by
  /// flipperlib's chunked read and write, and by a move's delete.
  /// flipperlib's own default.
  @override
  Duration reconnectTimeout = const Duration(seconds: 90);

  @override
  bool get isRpcReady => true;

  @override
  FlipperMode get mode => FlipperMode.rpc;

  /// A client with no transport is the state the app is in before a link
  /// comes up, and the only thing an upload reads it for is a frame size.
  @override
  Transport? get transport => null;

  @override
  bool isLinkDropError(Object e) => dropIsLinkDrop && identical(e, _dropped);

  @override
  Future<T> runTask<T>(
    FlipperRequestPriority priority,
    Future<T> Function() body,
  ) => body();

  @override
  Future<List<Main>> callRpcFramesMulti(
    Future<void> Function(Future<void> Function(Main frame) sendFrame) send, {
    Duration timeout = const Duration(seconds: 8),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
    void Function(Main frame)? onFrame,
    bool retainFrames = true,
    bool interleavable = false,
  }) async {
    onWrite?.call();
    if (refuses != null) throw refuses!;
    await send((_) async {});
    return const [];
  }

  List<Main> _framesFor(Main request) {
    if (request.hasStorageListRequest()) {
      if (listRefuses != null) throw listRefuses!;
      return [listingOf(tree, request.storageListRequest.path)];
    }
    if (request.hasStorageDeleteRequest()) {
      deletes.add(request.storageDeleteRequest.path);
      onDelete?.call();
    }
    if (request.hasStorageReadRequest()) {
      reads++;
      onRead?.call();
    }
    if (refuses != null) throw refuses!;
    return const [];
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
    final frames = _framesFor(request);
    for (final frame in frames) {
      onFrame?.call(frame);
    }
    return frames;
  }

  @override
  Future<FlipperRpcBatch<T>> callRpc<T extends GeneratedMessage>(
    Main request,
    T? Function(Main frame) pick, {
    Duration timeout = const Duration(seconds: 8),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
    void Function(Main frame)? onFrame,
  }) async {
    final frames = _framesFor(request);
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
  TestWidgetsFlutterBinding.ensureInitialized();

  late _RefusingFlipper client;
  late FileManagerController ctrl;

  setUp(() {
    client = _RefusingFlipper();
    ctrl = FileManagerController(client: client, initialPath: '/ext');
    addTearDown(ctrl.dispose);
  });

  group('the reason an operation failed', () {
    test('is what the device said', () async {
      client.refuses = StateError('ERROR_STORAGE_DENIED');

      expect(await ctrl.delete('/ext/keep.sub'), isFalse);
      expect(ctrl.lastFailure, contains('ERROR_STORAGE_DENIED'));
    });

    // The bug itself: a refresh is the first thing that follows an operation,
    // so a reason the refresh clears is one the page can never read.
    test('survives the refresh that follows the operation', () async {
      client.refuses = StateError('ERROR_STORAGE_DENIED');
      await ctrl.delete('/ext/keep.sub');

      await ctrl.refresh();

      expect(ctrl.lastFailure, contains('ERROR_STORAGE_DENIED'));
    });

    test('is replaced by the next failure, not added to', () async {
      client.refuses = StateError('ERROR_STORAGE_DENIED');
      await ctrl.delete('/ext/keep.sub');
      client.refuses = StateError('ERROR_STORAGE_NOT_READY');

      await ctrl.rename('/ext/a.sub', '/ext/b.sub');

      expect(ctrl.lastFailure, contains('ERROR_STORAGE_NOT_READY'));
      expect(ctrl.lastFailure, isNot(contains('DENIED')));
    });

    test('is nothing at all until something fails', () {
      expect(ctrl.lastFailure, isNull);
    });

    test('is not set by an operation that worked', () async {
      expect(await ctrl.delete('/ext/keep.sub'), isTrue);
      expect(ctrl.lastFailure, isNull);
    });
  });

  group('the listing error', () {
    // Unchanged, and deliberately the other way round: it describes what is
    // on screen now, so the next listing is meant to replace it.
    test('is still cleared by a refresh', () async {
      client.listRefuses = StateError('ERROR_STORAGE_NOT_READY');
      await ctrl.refresh();
      expect(ctrl.error, isNotNull);

      client.listRefuses = null;
      await ctrl.refresh();

      expect(ctrl.error, isNull);
    });

    // A listing that fails is not something the user asked for, and the panel
    // renders it for as long as it applies. Letting it through here would put
    // a stale reason on the next delete the user is told about.
    test('is not the reason an operation gets blamed for', () async {
      client.listRefuses = StateError('ERROR_STORAGE_NOT_READY');

      await ctrl.refresh();

      expect(ctrl.error, contains('ERROR_STORAGE_NOT_READY'));
      expect(ctrl.lastFailure, isNull);
    });
  });

  // The path the issue named: the page reads the reason, then refreshes, then
  // renders "Upload failed for 1 file(s): {reason}".
  group('an upload the device refused', () {
    test('still has its reason after the listing is rebuilt', () async {
      client.refuses = StateError('ERROR_STORAGE_FULL');

      expect(await ctrl.writeBytes('/ext/big.bin', const [1, 2, 3]), isFalse);
      final reason = ctrl.lastFailure;
      await ctrl.refresh();

      expect(reason, contains('ERROR_STORAGE_FULL'));
      expect(ctrl.lastFailure, reason);
      expect(ctrl.error, isNull, reason: 'which is why it could not be this');
    });
  });

  // Every file after a lost Flipper failed the same way, and each one only
  // after the thirty seconds the write waited for a reconnect: hours for a
  // folder. A failure with the Flipper gone now ends the batch. #615.
  //
  // The batch does not wait for a reconnect or try a file again: a read or
  // a write the link drops under does both inside flipperlib, up to the
  // reconnect's own deadline. #618. A move's delete, which flipperlib does
  // not restart, is the one exception. Unless a case sets `dropIsLinkDrop`,
  // this fake's drop is not a link drop to flipperlib, so what is left is the
  // batch's own half: whether to go on.
  group('a batch', () {
    late List<String> paths;
    var writes = 0;

    setUp(() {
      final local = useTempRoot();
      paths = [
        for (final name in ['a.sub', 'b.sub', 'c.sub'])
          (io.File(
            '${local.path}${io.Platform.pathSeparator}$name',
          )..writeAsStringSync(name)).path,
      ];
      writes = 0;
      client.onWrite = () => writes++;
    });

    test('stops at a file that failed with the Flipper gone', () async {
      client.drop(reconnecting: false);

      final result = await ctrl.uploadLocal(paths, into: ctrl.path);

      expect(writes, 1, reason: 'the files after it were not tried');
      expect(result.failed, 3, reason: 'and are counted as not sent');
      expect(ctrl.lastFailure, l10n.fmTransferDeviceGone);
    });

    // The other half: a refusal from a Flipper that is still there - a full
    // card, a denied path - says nothing about the next file.
    test('goes on past a file the Flipper itself refused', () async {
      client.refuses = StateError('ERROR_STORAGE_DENIED');

      final result = await ctrl.uploadLocal(paths, into: ctrl.path);

      expect(writes, 3);
      expect(result.failed, 3);
      expect(ctrl.lastFailure, contains('ERROR_STORAGE_DENIED'));
    });

    // An automatic reconnect reads as not alive too, and the Flipper is back
    // soon after: a batch that stopped on `isAlive` alone would count every
    // file after a BLE drop as failed. The next file's own read or write
    // waits for the reconnect.
    test(
      'goes on past a file that failed while its Flipper reconnected',
      () async {
        client.drop();
        // What the case stands on: a binding that is reconnecting, which is
        // neither alive nor gone.
        final binding = client.bindCurrentSession();
        expect(binding.isAlive, isFalse);
        expect(binding.isConnecting, isTrue);

        final result = await ctrl.uploadLocal(paths, into: ctrl.path);

        expect(
          ctrl.lastFailure,
          contains('No active transport'),
          reason: 'the last file failed, and the batch did not stop',
        );
        expect(writes, 3, reason: 'b.sub and c.sub were tried, none twice');
        expect(result.failed, 3);
        expect(client.waits, isEmpty, reason: 'the batch waits for nothing');
      },
    );

    // A file that failed while the user was cancelling it comes back as a
    // failure where flipperlib could not see the cancel - here a local save,
    // after a read that came through - and the batch still ends cancelled.
    // On its last file, which has no file after it to notice the cancel.
    test(
      'ends cancelled when its last file failed as it was cancelled',
      () async {
        final local = useTempRoot();
        // A folder where b.sub would be saved, so the save fails.
        io.Directory('${local.path}${io.Platform.pathSeparator}b.sub')
            .createSync();
        client.onRead = () {
          if (client.reads == 2) ctrl.cancelTransfer();
        };

        await expectLater(
          ctrl
              .downloadEntriesTo([
                for (final name in ['a.sub', 'b.sub'])
                  RemoteEntry(path: '/ext/$name', size: 0, isDir: false),
              ], destDir: local.path)
              .timeout(const Duration(seconds: 1)),
          throwsA(isA<FlipperReadCancelledException>()),
        );
        expect(client.reads, 2);
      },
    );

    // The batch's share of a drop flipperlib repairs: nothing. The write
    // waits for its Flipper and goes again inside flipperlib, and the batch
    // sees one file that went through.
    test('goes through a link drop flipperlib repairs', () async {
      client
        ..drop()
        ..dropIsLinkDrop = true
        ..comesBackOnWait();

      final result = await ctrl.uploadLocal(paths, into: ctrl.path);

      expect(writes, 4, reason: 'a.sub twice, inside flipperlib, then b and c');
      expect(result.failed, 0);
      expect(ctrl.lastFailure, isNull);
      expect(client.waits, hasLength(1), reason: "flipperlib's wait, once");
    });

    // A Cancel is what a frozen progress bar draws, and flipperlib's wait
    // for the reconnect is where it freezes. The batch hands it the cancel,
    // and the wait ends on it within one poll rather than at the reconnect's
    // deadline.
    test("takes a cancel during its Flipper's reconnect at once", () async {
      client
        ..drop()
        ..dropIsLinkDrop = true
        ..cancelsOnWait(ctrl.cancelTransfer);

      await expectLater(
        ctrl
            .uploadLocal(paths, into: ctrl.path)
            .timeout(const Duration(seconds: 2)),
        throwsA(isA<FlipperWriteCancelledException>()),
      );
      expect(writes, 1, reason: 'no restart after the cancel');
      expect(client.waits, hasLength(1));
    });

    test(
      "takes a cancel during its Flipper's reconnect at once, downloading",
      () async {
        final local = useTempRoot();
        client
          ..drop()
          ..dropIsLinkDrop = true
          ..cancelsOnWait(ctrl.cancelTransfer);

        await expectLater(
          ctrl
              .downloadEntriesTo([
                for (final name in ['a.sub', 'b.sub'])
                  RemoteEntry(path: '/ext/$name', size: 0, isDir: false),
              ], destDir: local.path)
              .timeout(const Duration(seconds: 2)),
          throwsA(isA<FlipperReadCancelledException>()),
        );
        expect(client.reads, 1, reason: 'no restart after the cancel');
        expect(client.waits, hasLength(1));
      },
    );

    // A move's delete has no restart in flipperlib. A drop under it left the
    // copy at its destination and the source in place, counted as failed;
    // it waits for its Flipper and asks once more instead. Its drops are
    // link drops to flipperlib in every case here.
    group("a move's delete", () {
      const folder = RemoteEntry(path: '/ext/src/X', isDir: true, size: 0);

      setUp(() {
        client
          ..tree = {
            '/ext/src': [tag('x.sub', size: 0)],
            '/ext/src/X': [dir('deep')],
            '/ext/src/X/deep': [tag('x.sub', size: 0)],
          }
          ..dropIsLinkDrop = true;
      });

      Future<int> move([
        RemoteEntry source = const RemoteEntry(
          path: '/ext/src/x.sub',
          isDir: false,
          size: 0,
        ),
      ]) async {
        final moved = await ctrl.copyInto(
          [source],
          into: ctrl.path,
          move: true,
        );
        return moved.failed;
      }

      test('goes again once its Flipper is back', () async {
        client
          ..onDelete = () {
            if (client.deletes.length == 1) client.drop();
          }
          ..comesBackOnWait();

        expect(await move(), 0);
        expect(client.deletes, ['/ext/src/x.sub', '/ext/src/x.sub']);
        expect(client.waits, hasLength(1));
        expect(ctrl.lastFailure, isNull);
      });

      test('of a folder it emptied goes again too', () async {
        client
          ..onDelete = () {
            if (client.deletes.length == 2) client.drop();
          }
          ..comesBackOnWait();

        expect(await move(folder), 0);
        expect(client.deletes, [
          '/ext/src/X/deep/x.sub',
          '/ext/src/X/deep',
          '/ext/src/X/deep',
          '/ext/src/X',
        ]);
        expect(ctrl.lastFailure, isNull);
      });

      test('stops between two folders on a cancel', () async {
        client.onDelete = () {
          if (client.deletes.length == 2) ctrl.cancelTransfer();
        };

        await expectLater(
          move(folder),
          throwsA(isA<FlipperCancelledException>()),
        );
        expect(client.deletes.last, '/ext/src/X/deep');
      });

      // The first delete can land before its answer is lost. Asked again,
      // the source is already gone - which is the move done, not a failure.
      test('that landed before the drop is done', () async {
        client
          ..onDelete = () {
            if (client.deletes.length == 1) {
              client.drop();
            } else {
              client.refuses = FlipperRpcStorageNotExistException(
                Main(commandStatus: CommandStatus.ERROR_STORAGE_NOT_EXIST),
              );
            }
          }
          ..comesBackOnWait();

        expect(await move(), 0);
        expect(client.deletes, hasLength(2));
        expect(ctrl.lastFailure, isNull);
      });

      // The same freeze as a transfer's, on a wait that is the batch's own.
      test('takes a cancel during its wait at once', () async {
        client
          ..onDelete = client.drop
          ..cancelsOnWait(ctrl.cancelTransfer);

        await expectLater(
          move().timeout(const Duration(seconds: 2)),
          throwsA(isA<FlipperCancelledException>()),
        );
        expect(client.deletes, hasLength(1), reason: 'not asked again');
        expect(
          ctrl.lastFailure,
          contains('No active transport'),
          reason: 'the source left behind is on record',
        );
      });

      // Only a drop is worth asking again. A Flipper that refused a delete
      // never left - a wait for it answers at once - and would only refuse
      // the second request too; the refusal is told apart by what it is.
      test('the Flipper refused is not asked again', () async {
        client
          ..onDelete = () {
            client.refuses = StateError('ERROR_STORAGE_DENIED');
          }
          ..waitAnswer = () async => true;

        expect(await move(), 1);
        expect(client.deletes, hasLength(1));
        expect(client.waits, isEmpty);
        expect(ctrl.lastFailure, contains('ERROR_STORAGE_DENIED'));
      });
    });

    // A file the user chose to skip at the conflict question is not a failure
    // because the batch stopped before it.
    test('counts a file the user skipped as skipped when it stops', () async {
      client
        ..tree = {
          '/ext': [tag('c.sub', size: 5)],
        }
        ..drop(reconnecting: false);

      final result = await ctrl.uploadLocal(
        paths,
        into: ctrl.path,
        resolve: (_, _, conflicts) async => ConflictResolution(
          choices: [for (final _ in conflicts) const ConflictChoice.skip()],
          skipIdentical: false,
        ),
      );

      expect(writes, 1);
      expect(result.failed, 2, reason: 'b.sub, and a.sub itself');
      expect(result.files, 2, reason: 'c.sub was never going to be sent');
    });

    // A folder copied in full before the Flipper went is left where it was:
    // its delete would only fail on the dead link and put that error in place
    // of the reason the batch stopped.
    test('a move that stops deletes no folder, and keeps its reason', () async {
      client.tree = {
        '/ext/src/X': [tag('x.sub', size: 0)],
        '/ext/src/Y': [tag('y.sub', size: 0)],
      };
      client.onWrite = () {
        if (++writes == 2) client.drop(reconnecting: false);
      };

      final moved = await ctrl.copyInto(
        [
          RemoteEntry(path: '/ext/src/X', isDir: true, size: 0),
          RemoteEntry(path: '/ext/src/Y', isDir: true, size: 0),
        ],
        into: ctrl.path,
        move: true,
      );

      expect(writes, 2, reason: 'x.sub went over, y.sub was the one refused');
      expect(client.deletes, [
        '/ext/src/X/x.sub',
      ], reason: 'the file moved before the Flipper went, and no folder');
      expect(moved.failed, 2, reason: 'neither folder was moved in full');
      expect(ctrl.lastFailure, l10n.fmTransferDeviceGone);
    });
  });

  // The app's own update closes the app, so it asks first while a transfer is
  // out (#549). Read from inside the write, because a count taken only once
  // the transfer has ended is empty with the counting gone too.
  group('a transfer, to the update that would stop it', () {
    test('counts as a file transfer while it runs', () async {
      final during = <List<FlipperWork>>[];
      client.onWrite = () => during.add(client.activity.running);

      expect(await ctrl.writeBytes('/ext/big.bin', const [1, 2, 3]), isTrue);

      expect(
        during,
        [
          [FlipperWork.fileTransfer],
        ],
        reason: 'the write has to reach the Flipper for this to mean anything',
      );
      expect(client.activity.running, isEmpty);
    });

    test('stops counting once a refused one has ended', () async {
      final during = <List<FlipperWork>>[];
      client
        ..refuses = StateError('ERROR_STORAGE_FULL')
        ..onWrite = () => during.add(client.activity.running);

      expect(await ctrl.writeBytes('/ext/big.bin', const [1, 2, 3]), isFalse);

      expect(during, [
        [FlipperWork.fileTransfer],
      ]);
      expect(client.activity.running, isEmpty);
    });
  });
}
