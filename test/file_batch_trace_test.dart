// A batch of files is one Sentry transaction, with each file a span under it.
//
// One transaction a file was eight envelopes a second for a folder of small
// files, and the native SDKs keep thirty on disk, deleting the oldest when
// more arrive than they can send - queued error reports included. On
// 2026-12-10 a 4,950-file upload took 600 of them with it. #636.
//
// Driven through the real controller and a real hub, because the claim is
// about what arrives: how many transactions, named what, and what is under
// them. A folder is the case that matters - one item, many files - and the
// one a check on the number of items picked would get wrong.
import 'dart:io' as io;

import 'package:flipperlib/flipperlib.dart' hide File;
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/archive/browser/controller.dart';
import 'package:sentry_flutter/sentry_flutter.dart';

import 'archive_fakes.dart';
import 'sentry_capture.dart';

/// An empty Flipper that takes every write, or fails each one with
/// [writeFailure]; [connected] false says it went away for good.
class _Flipper with FlipperRpcFake, ArchiveRpcFake {
  bool connected = true;

  @override
  bool get isConnected => connected;

  @override
  List<Main> framesFor(Main request) => request.hasStorageListRequest()
      ? [Main(storageListResponse: ListResponse())]
      : const [];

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
    local = io.Directory.systemTemp.createTempSync('batch_trace');
    addTearDown(() => local.deleteSync(recursive: true));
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
    await ctrl.uploadLocal([folder()]);
    await Sentry.close();

    expect(sent.map((t) => t.name), [
      'file.batch',
    ], reason: 'one envelope for the whole folder, not one per file');
    final batch = sent.single;
    expect(batch.childOperations, List.filled(3, 'file.transfer'));
    expect(batch.status, 'ok');
    expect(batch.data['files'], 3);
    expect(batch.data['bytes'], 600);
    expect(batch.data['upload'], isTrue);
    expect(batch.data['failed'], 0);
    expect(batch.data['skipped'], 0);
  });

  test('a single file is still a transaction of its own', () async {
    final file = io.File('${local.path}/one.nfc')..writeAsBytesSync([1, 2]);

    await ctrl.uploadLocal([file.path]);
    await Sentry.close();

    expect(sent.map((t) => t.name), ['file.transfer']);
    expect(sent.single.childOperations, isEmpty);
  });

  test('a batch with failed files is marked failed and counts them', () async {
    client.writeFailure = StateError('ERROR_STORAGE_FULL');

    final result = await ctrl.uploadLocal([folder()]);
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

  test('a batch the Flipper left says so', () async {
    client
      ..writeFailure = StateError('ERROR_STORAGE_FULL')
      ..connected = false;

    await ctrl.uploadLocal([folder()]);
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
}
