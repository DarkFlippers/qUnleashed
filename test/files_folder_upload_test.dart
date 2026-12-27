// What becomes of a folder upload, or of a copy on the Flipper, when one of its
// folders cannot be made at once, or at all. #766
//
// The app used to ignore whether a folder was made. Its files were sent all the
// same, and each failed because the folder was not there: whole folders were
// missing, under a reason that was not theirs. What is on the card at the end is
// what is checked here.
import 'dart:async';
import 'dart:io' as io;

import 'package:flipperlib/flipperlib.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:protobuf/protobuf.dart' show GeneratedMessage;
import 'package:qunleashed/pages/archive/browser/controller.dart';
import 'package:qunleashed/services/localization/l10n.dart';

import 'archive_fakes.dart';
import 'card_flipper.dart';
import 'documents_root_fakes.dart';
import 'fake_device.dart';

/// What happens to one request before the card answers it. [carryOut] is for a
/// request that is carried out although its answer is lost.
typedef _Trouble = Future<void> Function(
  _Flipper flipper,
  void Function() carryOut,
);

/// Its time runs out behind a file that another transfer is sending.
Future<void> _unsent(_Flipper _, void Function() _) async =>
    throw FlipperUnsentTimeoutException('RPC timeout started=false');

Future<void> _unanswered(_Flipper _, void Function() _) async =>
    throw TimeoutException('RPC timeout started=true');

Future<void> _refused(_Flipper _, void Function() _) async =>
    throw FlipperRpcStorageDeniedException(
      Main(commandStatus: CommandStatus.ERROR_STORAGE_DENIED),
    );

/// The link drops, and the Flipper is on its way back.
Future<void> _drops(_Flipper flipper, void Function() _) async {
  flipper.down = true;
  throw LinkDropped();
}

/// The Flipper goes away and does not come back.
Future<void> _leaves(_Flipper flipper, void Function() _) async {
  flipper
    ..down = true
    ..gone = true;
  throw LinkDropped();
}

/// [trouble] with only the answer lost: what was asked for is done.
_Trouble _done(_Trouble trouble) => (flipper, carryOut) {
  carryOut();
  return trouble(flipper, carryOut);
};

/// A Flipper with a card, whose link and answers can fail.
class _Flipper extends CardFlipper {
  _Flipper() : super({});

  /// The troubles waiting for each request, such as `mkdir /ext/a`. Each try
  /// meets the next one, and with none left it is answered.
  final troubles = <String, List<_Trouble>>{};

  /// Every listing, new folder, read, write and delete, as in [troubles].
  final asked = <String>[];

  Iterable<String> askedFor(String verb) =>
      asked.where((what) => what.startsWith('$verb '));

  bool down = false;
  bool gone = false;

  /// How often the way back was waited for, and what that wait does: the
  /// Flipper is back, unless a case says otherwise.
  int waits = 0;
  Future<bool> Function()? onWait;

  @override
  Future<bool> waitForRpcSession(Duration timeout) async {
    waits++;
    if (gone) return false;
    if (onWait case final wait?) return wait();
    down = false;
    return true;
  }

  @override
  bool isLinkDropError(Object e) => e is LinkDropped;

  @override
  bool get isConnected => !down;

  @override
  FlipperSessionBinding bindCurrentSession() => gone
      ? const FlipperSessionBinding.unbound()
      : FlipperSessionBinding.to(
          flipperDevice(archiveTestDevice, archiveTestDevice),
          connecting: down,
        );

  Future<void> _meet(String what, void Function() carryOut) async {
    asked.add(what);
    if (down) throw LinkDropped();
    final waiting = troubles[what];
    if (waiting == null || waiting.isEmpty) return;
    await waiting.removeAt(0)(this, carryOut);
  }

  @override
  Future<FlipperRpcBatch<T>> callRpc<T extends GeneratedMessage>(
    Main request,
    T? Function(Main frame) pick, {
    Duration timeout = const Duration(seconds: 8),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
    void Function(Main frame)? onFrame,
  }) async {
    if (request.hasStorageListRequest()) {
      await _meet('list ${request.storageListRequest.path}', () {});
    }
    return super.callRpc(request, pick, timeout: timeout, onFrame: onFrame);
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
    if (request.hasStorageMkdirRequest()) {
      expect(
        interleavable,
        isFalse,
        reason: 'it would close the file another transfer is writing',
      );
      await _meet(
        'mkdir ${request.storageMkdirRequest.path}',
        () => framesFor(request),
      );
    } else if (request.hasStorageReadRequest()) {
      await _meet('read ${request.storageReadRequest.path}', () {});
    } else if (request.hasStorageDeleteRequest()) {
      await _meet('delete ${request.storageDeleteRequest.path}', () {});
    }
    return super.callRpcFrames(request, onFrame: onFrame);
  }

  @override
  Future<List<Main>> callRpcFramesMulti(
    Future<void> Function(Future<void> Function(Main frame) sendFrame) send, {
    Duration timeout = const Duration(seconds: 8),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
    void Function(Main frame)? onFrame,
    bool retainFrames = true,
    bool interleavable = false,
  }) => super.callRpcFramesMulti(
    (sendFrame) => send((frame) async {
      await _meet('write ${frame.storageWriteRequest.path}', () {});
      await sendFrame(frame);
    }),
  );
}

void main() {
  late _Flipper flipper;
  late FileManagerController ctrl;
  late io.Directory local;

  setUp(() {
    flipper = _Flipper();
    addTearDown(flipper.close);
    ctrl = FileManagerController(client: flipper, initialPath: '/ext');
    addTearDown(ctrl.dispose);
    local = useTempRoot();
  });

  /// Puts [paths] on this computer: a folder when it ends with a slash, and a
  /// file that holds its own path otherwise.
  void onComputer(List<String> paths) {
    for (final path in paths) {
      if (path.endsWith('/')) {
        io.Directory('${local.path}/$path').createSync(recursive: true);
      } else {
        io.File('${local.path}/$path')
          ..createSync(recursive: true)
          ..writeAsStringSync(path);
      }
    }
  }

  Future<({int files, int failed})> upload(
    List<String> names, {
    ConflictResolver? resolve,
  }) => ctrl
      .uploadLocal(
        [for (final name in names) '${local.path}/$name'],
        into: '/ext',
        resolve: resolve,
      )
      .timeout(const Duration(seconds: 5));

  /// Three folders with a file each.
  Future<({int files, int failed})> uploadThree() {
    onComputer(['a/1.sub', 'b/2.sub', 'c/3.sub']);
    return upload(['a', 'b', 'c']);
  }

  void expectAllThree() {
    expect(flipper.files, {
      '/ext/a/1.sub': 'a/1.sub',
      '/ext/b/2.sub': 'b/2.sub',
      '/ext/c/3.sub': 'c/3.sub',
    });
    expect(ctrl.lastFailure, isNull);
  }

  group(
    'a folder that cannot be made at once is made, and all files arrive,',
    () {
      for (final (what, troubles, waits) in <(String, List<_Trouble>, int)>[
        ('when it waits behind another file', [_unsent, _unsent, _unsent], 0),
        ('when no answer comes', [_unanswered], 0),
        ('when only the answer is lost', [_done(_unanswered)], 0),
        ('when it waits again after that', [_unsent, _unanswered, _unsent], 0),
        ('when the link drops', [_drops], 1),
        ('when the link drops after it was made', [_done(_drops)], 1),
        ('when no answer comes and the link drops', [_unanswered, _drops], 1),
      ]) {
        test(what, () async {
          flipper.troubles['mkdir /ext/b'] = [...troubles];

          expect(await uploadThree(), (files: 3, failed: 0));
          expectAllThree();
          expect(flipper.askedFor('mkdir'), [
            'mkdir /ext/a',
            for (final _ in troubles) 'mkdir /ext/b',
            'mkdir /ext/b',
            'mkdir /ext/c',
          ]);
          expect(flipper.waits, waits);
        });
      }
    },
  );

  group('a folder that is not made', () {
    // Asked again, it would be made: the trouble is met once.
    test('because the Flipper refused is not asked for again, and takes only '
        'what is in it', () async {
      onComputer([
        'set/no/1.sub',
        'set/no/deep/2.sub',
        'set/yes/3.sub',
        'set/4.sub',
      ]);
      flipper.troubles['mkdir /ext/set/no'] = [_refused];

      expect((await upload(['set'])).failed, 2);
      expect(flipper.files, {
        '/ext/set/yes/3.sub': 'set/yes/3.sub',
        '/ext/set/4.sub': 'set/4.sub',
      });
      expect(flipper.asked.where((what) => what.contains('/no')), [
        'mkdir /ext/set/no',
      ], reason: 'nothing below it is asked for or written');
      expect(ctrl.lastFailure, contains('ERROR_STORAGE_DENIED'));
    });

    for (final (what, trouble, reason) in [
      ('no answer comes twice', _unanswered, 'RPC timeout'),
      ('the link drops twice', _drops, 'Disconnected'),
    ]) {
      test('because $what is given up, and the others go on', () async {
        flipper.troubles['mkdir /ext/b'] = [trouble, trouble];

        expect((await uploadThree()).failed, 1);
        expect(flipper.files.keys, ['/ext/a/1.sub', '/ext/c/3.sub']);
        expect(
          flipper.askedFor('mkdir').where((what) => what.endsWith('/b')),
          hasLength(2),
        );
        expect(ctrl.lastFailure, contains(reason));
      });
    }

    for (final (what, inside, failed) in [
      ('that is empty counts once', ['no/'], 1),
      ('that holds an empty folder counts once', ['no/deep/'], 1),
      (
        'counts its files and the empty folders in it',
        ['no/1.sub', 'no/deep/'],
        2,
      ),
    ]) {
      test(what, () async {
        onComputer(inside);
        flipper.troubles['mkdir /ext/no'] = [_refused];

        expect((await upload(['no'])).failed, failed);
        expect(flipper.has('/ext/no'), isFalse);
        expect(ctrl.lastFailure, contains('ERROR_STORAGE_DENIED'));
      });
    }

    test('to upload into says why', () async {
      onComputer(['1.sub']);
      flipper.troubles['mkdir /ext/nfc'] = [_refused];

      final result = await ctrl.uploadLocal(
        ['${local.path}/1.sub'],
        into: '/ext/nfc',
        createInto: true,
      );

      expect(result, (files: 0, failed: 1));
      expect(flipper.asked, ['mkdir /ext/nfc']);
      expect(ctrl.lastFailure, contains('ERROR_STORAGE_DENIED'));
    });
  });

  group('with the Flipper gone', () {
    test('a listing says so', () async {
      flipper.troubles['list /ext'] = [_leaves];

      expect(await uploadThree(), (files: 0, failed: 3));
      expect(flipper.asked, ['list /ext']);
      expect(ctrl.lastFailure, l10n.fmTransferDeviceGone);
    });

    test('no other folder is asked for', () async {
      flipper.troubles['mkdir /ext/b'] = [_leaves];

      expect((await uploadThree()).failed, 3);
      expect(flipper.askedFor('mkdir'), ['mkdir /ext/a', 'mkdir /ext/b']);
      expect(ctrl.lastFailure, l10n.fmTransferDeviceGone);
    });

    test('empty folders say so too', () async {
      onComputer(['a/', 'b/', 'c/']);
      flipper.troubles['mkdir /ext/b'] = [_leaves];

      expect((await upload(['a', 'b', 'c'])).failed, 2);
      expect(ctrl.lastFailure, l10n.fmTransferDeviceGone);
    });

    test(
      'and an empty folder that was moved stays, with that reason',
      () async {
        flipper.folders.addAll(['/ext/from/a', '/ext/from/b', '/ext/to']);
        flipper.troubles['mkdir /ext/to/b'] = [_leaves];

        final moved = await ctrl.copyInto(
          [
            for (final name in ['a', 'b'])
              RemoteEntry(path: '/ext/from/$name', size: 0, isDir: true),
          ],
          into: '/ext/to',
          move: true,
        );

        expect(moved.failed, 2);
        expect(flipper.askedFor('delete'), isEmpty);
        expect(ctrl.lastFailure, l10n.fmTransferDeviceGone);
      },
    );
  });

  group('a cancel ends the transfer at once, as cancelled,', () {
    Future<void> expectCancelled(Future<Object?> transfer) async {
      final before = {...flipper.files};
      await expectLater(
        transfer.timeout(const Duration(seconds: 5)),
        throwsA(isA<FlipperWriteCancelledException>()),
      );
      expect(ctrl.lastFailure, isNull, reason: 'cancelled, and not failed');
      expect(flipper.files, before);
    }

    for (final (what, request) in [
      ('while a folder waits behind another file', 'mkdir /ext/b'),
      ('while a listing does', 'list /ext'),
    ]) {
      test(what, () async {
        final held = Completer<void>();
        flipper.troubles[request] = [
          (_, _) {
            Timer.run(ctrl.cancelTransfer);
            return held.future;
          },
        ];

        await expectCancelled(uploadThree());
        expect(flipper.asked.last, request);

        // It was in the queue all the same, and nobody is left to hear this.
        held.completeError(LinkDropped());
        await pumpEventQueue();
        expect(ctrl.lastFailure, isNull);
      });
    }

    for (final (what, request) in [
      ('a folder is made', 'mkdir /ext/b'),
      ('one is listed', 'list /ext'),
    ]) {
      test('while the Flipper is on its way back as $what', () async {
        flipper
          ..troubles[request] = [_drops]
          ..onWait = () {
            Timer.run(ctrl.cancelTransfer);
            return Completer<bool>().future;
          };

        await expectCancelled(uploadThree());
        expect(flipper.asked.last, request);
        expect(flipper.asked.where((what) => what == request), hasLength(1));
      });
    }

    test('a download too', () async {
      flipper
        ..troubles['list /ext/b'] = [_drops]
        ..onWait = () {
          Timer.run(ctrl.cancelTransfer);
          return Completer<bool>().future;
        };

      await expectLater(
        ctrl
            .downloadEntriesTo([
              RemoteEntry(path: '/ext/b', size: 0, isDir: true),
            ], destDir: local.path)
            .timeout(const Duration(seconds: 5)),
        throwsA(isA<FlipperReadCancelledException>()),
      );
      expect(ctrl.lastFailure, isNull);
    });

    // One item has no bar, only its row. Without one there was nothing on
    // screen for as long as the first listing waited.
    for (final (what, isDir, start) in [
      ('an uploaded folder', true, () => upload(['a'])),
      ('an uploaded file', false, () => upload(['x.sub'])),
      (
        'a copied folder',
        true,
        () => ctrl.copyInto(
          [RemoteEntry(path: '/ext/from/a', size: 0, isDir: true)],
          into: '/ext',
          move: false,
        ),
      ),
    ]) {
      test('from the row of $what, there before the first listing', () async {
        onComputer(['a/1.sub', 'x.sub']);
        flipper.files['/ext/from/a/1.sub'] = '1';
        final path = isDir ? '/ext/a' : '/ext/x.sub';
        List<RemoteEntry>? rows;
        flipper.troubles['list /ext'] = [
          (_, _) {
            rows = ctrl.entries;
            Timer.run(() => ctrl.cancelEntry(path));
            return Completer<void>().future;
          },
        ];

        await expectCancelled(start());
        expect(rows!.map((row) => (row.path, row.isDir)), [(path, isDir)]);
        expect(rows!.single.size, isDir ? 0 : 'x.sub'.length);
      });
    }
  });

  test('a file that is not on this computer has no row', () async {
    List<RemoteEntry>? rows;
    flipper.troubles['list /ext'] = [(_, _) async => rows = ctrl.entries];

    expect((await upload(['gone.sub'])).failed, 1);
    expect(rows, isEmpty);
  });

  test('a file sent under another name has one row, with that name', () async {
    onComputer(['x.sub']);
    flipper.files['/ext/x.sub'] = 'old';
    List<RemoteEntry>? rows;
    flipper.troubles['write /ext/y.sub'] = [
      (_, _) async => rows = ctrl.entries,
    ];

    await upload(
      ['x.sub'],
      resolve: (_, _, _) async => const ConflictResolution(
        choices: [ConflictChoice.rename('y.sub')],
        skipIdentical: false,
      ),
    );

    // Not listed here, so a row for the old name could only be a leftover.
    expect(rows!.map((row) => row.name), ['y.sub']);
    expect(flipper.files, {'/ext/x.sub': 'old', '/ext/y.sub': 'x.sub'});
  });

  // Asked for, it could fail, and its files with it.
  test('a folder that is there already is not asked for', () async {
    flipper.files['/ext/b/deep/old.sub'] = 'old';
    onComputer(['b/deep/2.sub']);

    expect((await uploadThree()).failed, 0);
    expect(flipper.askedFor('mkdir'), ['mkdir /ext/a', 'mkdir /ext/c']);
    expect(held(flipper, '/ext/b/deep'), {
      'old.sub': 'old',
      '2.sub': 'b/deep/2.sub',
    });
  });

  // Every folder that is there already is listed first, and so is the one that
  // all of it goes into. Without its listing a folder is left out whole.
  group('a folder that cannot be listed at once is listed, and goes over', () {
    for (final (what, trouble, waits) in [
      ('when that waits behind another file', _unsent, 0),
      ('when no answer comes', _unanswered, 0),
      ('when the link drops', _drops, 1),
    ]) {
      test('$what, uploaded', () async {
        flipper.files['/ext/b/old.sub'] = 'old';
        flipper.troubles['list /ext'] = [trouble];

        expect(await uploadThree(), (files: 3, failed: 0));
        flipper.files.remove('/ext/b/old.sub');
        expectAllThree();
        expect(flipper.waits, waits);
      });

      test('$what, into a folder that is there', () async {
        flipper.files['/ext/b/old.sub'] = 'old';
        flipper.troubles['list /ext/b'] = [trouble];

        expect(await uploadThree(), (files: 3, failed: 0));
        flipper.files.remove('/ext/b/old.sub');
        expectAllThree();
        expect(flipper.waits, waits);
      });

      test('$what, downloaded', () async {
        flipper.files.addAll({'/ext/b/1.sub': '1', '/ext/b/deep/2.sub': '2'});
        flipper.troubles['list /ext/b/deep'] = [trouble];

        final failed = await ctrl.downloadEntriesTo([
          RemoteEntry(path: '/ext/b', size: 0, isDir: true),
        ], destDir: local.path);

        expect(failed, 0);
        expect(io.File('${local.path}/b/deep/2.sub').readAsStringSync(), '2');
        expect(ctrl.lastFailure, isNull);
        expect(flipper.waits, waits);
      });
    }

    test('but not when the link drops twice, and the others go on', () async {
      flipper.files['/ext/b/old.sub'] = 'old';
      flipper.troubles['list /ext/b'] = [_drops, _drops];

      expect((await uploadThree()).failed, 1);
      expect(flipper.files.keys, [
        '/ext/b/old.sub',
        '/ext/a/1.sub',
        '/ext/c/3.sub',
      ]);
      expect(ctrl.lastFailure, contains('Disconnected'));
    });
  });

  // The app reads each file from the Flipper and writes it back, so it makes the
  // same folders.
  group('a folder copied on the Flipper', () {
    final set = RemoteEntry(path: '/ext/set', size: 0, isDir: true);

    setUp(() {
      flipper.folders.add('/ext/to');
      flipper.files.addAll({
        '/ext/set/a/1.sub': '1',
        '/ext/set/b/2.sub': '2',
        '/ext/set/b/deep/3.sub': '3',
        '/ext/set/c/4.sub': '4',
      });
    });

    Future<({int failed, int skipped})> copy({bool move = false}) => ctrl
        .copyInto([set], into: '/ext/to', move: move)
        .timeout(const Duration(seconds: 5));

    for (final (what, request) in [
      ('made', 'mkdir /ext/to/set/b'),
      ('listed', 'list /ext/set/b'),
    ]) {
      test('arrives whole when the link drops while one is $what', () async {
        final before = {...flipper.files};
        flipper.troubles[request] = [_drops];

        expect(await copy(), (failed: 0, skipped: 0));
        expect(flipper.files, {
          ...before,
          for (final MapEntry(:key, :value) in before.entries)
            key.replaceFirst('/ext', '/ext/to'): value,
        });
        expect(flipper.waits, 1);
        expect(ctrl.lastFailure, isNull);
      });
    }

    test('goes without the one the Flipper refused', () async {
      flipper.troubles['mkdir /ext/to/set/b'] = [_refused];

      expect((await copy()).failed, 1, reason: 'the one item it was given');
      expect(held(flipper, '/ext/to/set/a'), {'1.sub': '1'});
      expect(held(flipper, '/ext/to/set/c'), {'4.sub': '4'});
      expect(flipper.asked.where((what) => what.contains('/ext/to/set/b')), [
        'mkdir /ext/to/set/b',
      ]);
      expect(flipper.askedFor('read'), [
        'read /ext/set/a/1.sub',
        'read /ext/set/c/4.sub',
      ], reason: 'what cannot be written is not read either');
      expect(ctrl.lastFailure, contains('ERROR_STORAGE_DENIED'));
    });

    test('counts when it is empty and the Flipper refused it', () async {
      flipper.folders.add('/ext/none');
      flipper.troubles['mkdir /ext/to/none'] = [_refused];

      final copied = await ctrl.copyInto(
        [RemoteEntry(path: '/ext/none', size: 0, isDir: true)],
        into: '/ext/to',
        move: false,
      );

      expect(copied, (failed: 1, skipped: 0));
    });

    test('and moved leaves what is in that one where it was', () async {
      flipper.troubles['mkdir /ext/to/set/b'] = [_refused];

      expect((await copy(move: true)).failed, 1);
      expect(flipper.files, {
        '/ext/set/b/2.sub': '2',
        '/ext/set/b/deep/3.sub': '3',
        '/ext/to/set/a/1.sub': '1',
        '/ext/to/set/c/4.sub': '4',
      });
      expect(ctrl.lastFailure, contains('ERROR_STORAGE_DENIED'));
    });
  });
}
