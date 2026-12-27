// A batch of files written to the Flipper is one Sentry transaction, with each
// file a span under it. Why: `_traceBatch` in the controller, and #636.
//
// Driven through the real controller and a real hub, because the claim is
// about what arrives: how many transactions, named what, and what is under
// them. A folder is the case that matters - one item, many files - and the
// one a check on the number of items picked would get wrong.
import 'dart:io' as io;

import 'package:flipperlib/flipperlib.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/archive/browser/controller.dart';
import 'package:sentry_flutter/sentry_flutter.dart';

import 'archive_fakes.dart';
import 'documents_root_fakes.dart';
import 'sentry_capture.dart';

/// A Flipper holding [tree], that takes every write or fails each one with
/// [writeFailure], and makes every folder but [refused]; [connected] false says
/// it went away for good, and [leavesAt] makes it go when that folder is made.
class _Flipper with FlipperRpcFake, ArchiveRpcFake {
  bool connected = true;
  Map<String, List<File>> tree = {};
  String? refused;
  String? leavesAt;

  @override
  bool get isConnected => connected;

  @override
  List<Main> framesFor(Main request) {
    if (request.hasStorageMkdirRequest()) {
      final path = request.storageMkdirRequest.path;
      if (path == refused) {
        throw FlipperRpcStorageDeniedException(
          Main(commandStatus: CommandStatus.ERROR_STORAGE_DENIED),
        );
      }
      if (path == leavesAt) {
        connected = false;
        throw LinkDropped();
      }
    }
    return request.hasStorageListRequest()
        ? [listingOf(tree, request.storageListRequest.path)]
        : const [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Flipper client;
  late FileManagerController ctrl;
  late List<SentryTransaction> sent;
  late io.Directory local;

  setUp(() async {
    client = _Flipper();
    addTearDown(client.close);
    ctrl = FileManagerController(client: client, initialPath: '/ext');
    sent = await captureTransactions();
    local = useTempRoot();
  });

  /// A folder of three files of 100, 200 and 300 bytes.
  String folder() {
    final dir = io.Directory('${local.path}/badges')..createSync();
    for (final (i, size) in [100, 200, 300].indexed) {
      io.File('${dir.path}/$i.nfc').writeAsBytesSync(List.filled(size, i));
    }
    return dir.path;
  }

  test('a folder is one transaction, with a span for each file', () async {
    await ctrl.uploadLocal([folder()], into: ctrl.path);
    await Sentry.close();

    expect(sent.map((t) => t.name), [
      'file.batch',
    ], reason: 'one transaction for the whole folder, not one per file');
    final batch = sent.single;
    expect(batch.childOperations, List.filled(3, 'file.transfer'));
    expect(batch.status, 'ok');
    expect(batch.data['files'], 3);
    expect(batch.data['bytes'], 600);
    expect(batch.data['failed'], 0);
    expect(batch.data['skipped'], 0);
  });

  test('a single file is still a transaction of its own', () async {
    final file = io.File('${local.path}/one.nfc')..writeAsBytesSync([1, 2]);

    await ctrl.uploadLocal([file.path], into: ctrl.path);
    await Sentry.close();

    expect(sent.map((t) => t.name), ['file.transfer']);
    expect(sent.single.childOperations, isEmpty);
  });

  test('a batch with failed files is marked failed and counts them', () async {
    client.writeFailure = StateError('ERROR_STORAGE_FULL');

    final result = await ctrl.uploadLocal([folder()], into: ctrl.path);
    await Sentry.close();

    expect(result.failed, 3);
    final batch = sent.single;
    expect(batch.name, 'file.batch');
    expect(batch.status, 'internal_error');
    expect(batch.data['failed'], 3);
    expect(batch.data['failure'], 'files failed');
    expect(
      batch.childSpans.map((s) => s['status']),
      List.filled(3, 'internal_error'),
      reason: 'each refused write is still its own failed span',
    );
  });

  // They are not sent, so they have no span of their own to say so. #766
  test('the files of a folder that was not made count as failed', () async {
    client.refused = '/ext/badges/deep';
    final badges = folder();
    io.File('$badges/deep/4.nfc')
      ..createSync(recursive: true)
      ..writeAsBytesSync(List.filled(400, 4));

    await ctrl.uploadLocal([badges], into: ctrl.path);
    await Sentry.close();

    final batch = sent.single;
    expect(batch.status, 'internal_error');
    expect(batch.data['files'], 4);
    expect(batch.data['bytes'], 1000);
    expect(batch.data['failed'], 1);
    expect(batch.childOperations, List.filled(3, 'file.transfer'));
  });

  test('a batch the Flipper left says so', () async {
    client
      ..writeFailure = StateError('ERROR_STORAGE_FULL')
      ..connected = false;

    await ctrl.uploadLocal([folder()], into: ctrl.path);
    await Sentry.close();

    final batch = sent.single;
    expect(batch.data['failure'], 'flipper gone');
    expect(batch.childOperations, [
      'file.transfer',
    ], reason: 'the batch stops after the first failure with the Flipper gone');
    expect(
      batch.data['failed'],
      3,
      reason: 'the files never tried count as failed, as the result does',
    );
  });

  // No file is tried then, so no write is there to say it. #766
  test('a batch the Flipper left before its first file says so too', () async {
    client.leavesAt = '/ext/badges';

    await ctrl.uploadLocal([folder()], into: ctrl.path);
    await Sentry.close();

    final batch = sent.single;
    expect(batch.data['failure'], 'flipper gone');
    expect(batch.data['failed'], 3);
    expect(batch.childOperations, isEmpty);
  });

  test('a cancelled batch says cancelled, and what failed before it', () async {
    var writes = 0;
    client
      ..writeFailure = StateError('ERROR_STORAGE_FULL')
      ..onWrite = () {
        if (++writes == 2) ctrl.cancelTransfer();
      };

    await expectLater(
      ctrl.uploadLocal([folder()], into: ctrl.path),
      throwsA(isA<FlipperWriteCancelledException>()),
      reason: 'the cancel still reaches the caller',
    );
    await Sentry.close();

    final batch = sent.single;
    expect(
      batch.status,
      'cancelled',
      reason: 'the user changing their mind, not a broken invariant',
    );
    expect(batch.data['failure'], 'cancelled');
    expect(
      batch.data['failed'],
      1,
      reason: 'counted after the throw, so the cancel does not lose it',
    );
    expect(
      batch.childSpans.map((s) => s['status']),
      ['internal_error', 'cancelled'],
      reason:
          'the first file failed, the second was cancelled while it '
          'failed, and the third never started',
    );
  });

  test('a skipped file is counted, and is no failure', () async {
    client.tree = {
      '/ext': [tag('b.nfc', size: 5)],
    };
    final files = [
      for (final name in ['a.nfc', 'b.nfc', 'c.nfc'])
        (io.File('${local.path}/$name')..writeAsBytesSync([1])).path,
    ];

    final result = await ctrl.uploadLocal(
      files,
      into: ctrl.path,
      // No answer skips every conflict.
      resolve: (_, _, _) async => null,
    );
    await Sentry.close();

    expect(result.files, 2);
    final batch = sent.single;
    expect(batch.status, 'ok');
    expect(batch.data['skipped'], 1);
    expect(batch.data['failed'], 0);
    expect(batch.childOperations, hasLength(2));
  });

  test('a download is not traced', () async {
    await ctrl.downloadEntriesTo([
      for (final name in ['a.nfc', 'b.nfc'])
        RemoteEntry(path: '/ext/$name', size: 0, isDir: false),
    ], destDir: local.path);
    await Sentry.close();

    expect(
      sent,
      isEmpty,
      reason: 'reads are not traced, so there was no flood to gather',
    );
  });
}
