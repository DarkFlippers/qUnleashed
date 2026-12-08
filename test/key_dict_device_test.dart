// FlipperKeyDictDevice over a fake client: which requests a save sends, in
// which order, under which priority, and what a missing file reads as.
//
// The order is the point. The firmware's storage write truncates its target
// on the first frame, so a save that wrote the dictionary in place and then
// lost the link would leave the user with neither the old keys nor the new.
import 'package:flipperlib/flipperlib.dart' hide DateTime, File;
import 'package:flipperlib/flipperlib.dart' as fl show File;
import 'package:flutter_test/flutter_test.dart';
import 'package:protobuf/protobuf.dart' show GeneratedMessage;
import 'package:qunleashed/services/key_dicts/key_dict_device.dart';

import 'archive_fakes.dart';

const _path = '/ext/nfc/assets/mf_classic_dict_user.nfc';
const _tmp = '$_path.tmp';

/// A card in memory, reached the way the real client reaches one.
class _Card with FlipperRpcFake {
  _Card(this.disk);

  final Map<String, List<int>> disk;

  /// Every request, in order.
  final List<String> calls = [];

  /// The priority of every request, in order.
  final List<FlipperRequestPriority> priorities = [];

  /// Frames written so far to each path, joined.
  final Map<String, List<int>> _writing = {};

  /// Thrown by the next rename.
  Object? renameFailure;

  /// Thrown by every delete.
  Object? deleteFailure;

  /// Run when the upload is done, before the next request: an app on the
  /// Flipper writing the dictionary while the page's upload was under way.
  void Function()? afterUpload;

  @override
  FlipperSessionBinding bindCurrentSession() =>
      const FlipperSessionBinding.unbound();

  @override
  Future<List<Main>> callRpcFramesMulti(
    Future<void> Function(Future<void> Function(Main frame) sendFrame) send, {
    Duration timeout = const Duration(seconds: 8),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
    void Function(Main frame)? onFrame,
    bool retainFrames = true,
    bool interleavable = false,
  }) async {
    priorities.add(priority);
    await send((frame) async {
      final write = frame.storageWriteRequest;
      if (!_writing.containsKey(write.path)) calls.add('write ${write.path}');
      (_writing[write.path] ??= []).addAll(write.file.data);
      if (!frame.hasNext) disk[write.path] = _writing.remove(write.path)!;
    });
    afterUpload?.call();
    afterUpload = null;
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
  }) {
    priorities.add(priority);
    return super.callRpcFrames(
      request,
      timeout: timeout,
      priority: priority,
      onFrame: onFrame,
      onSent: onSent,
      retainFrames: retainFrames,
      interleavable: interleavable,
      pipelined: pipelined,
    );
  }

  @override
  Future<FlipperRpcBatch<T>> callRpc<T extends GeneratedMessage>(
    Main request,
    T? Function(Main frame) pick, {
    Duration timeout = const Duration(seconds: 8),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
    void Function(Main frame)? onFrame,
  }) {
    priorities.add(priority);
    return super.callRpc(
      request,
      pick,
      timeout: timeout,
      priority: priority,
      onFrame: onFrame,
    );
  }

  @override
  List<Main> framesFor(Main request) {
    if (request.hasStorageReadRequest()) {
      final path = request.storageReadRequest.path;
      calls.add('read $path');
      final bytes = disk[path];
      if (bytes == null) throw FlipperRpcStorageNotExistException(Main());
      return [
        Main(
          storageReadResponse: ReadResponse(file: fl.File(data: bytes)),
        ),
      ];
    }
    if (request.hasStorageMd5sumRequest()) {
      final path = request.storageMd5sumRequest.path;
      calls.add('md5 $path');
      final bytes = disk[path];
      if (bytes == null) throw FlipperRpcStorageNotExistException(Main());
      return [
        Main(
          storageMd5sumResponse: Md5sumResponse(
            md5sum: md5Of(bytes).toUpperCase(),
          ),
        ),
      ];
    }
    if (request.hasStorageListRequest()) {
      final dir = request.storageListRequest.path;
      calls.add('list $dir');
      final names = [
        for (final path in disk.keys)
          if (path.startsWith('$dir/')) path.substring(dir.length + 1),
      ];
      if (names.isEmpty) throw FlipperRpcStorageNotExistException(Main());
      return [
        Main(
          storageListResponse: ListResponse(
            file: [
              for (final name in names)
                fl.File(name: name, type: File_FileType.FILE),
              fl.File(name: 'a_folder', type: File_FileType.DIR),
            ],
          ),
        ),
      ];
    }
    if (request.hasStorageRenameRequest()) {
      final rename = request.storageRenameRequest;
      calls.add('rename ${rename.oldPath} -> ${rename.newPath}');
      final failure = renameFailure;
      if (failure != null) {
        renameFailure = null;
        throw failure;
      }
      disk[rename.newPath] = disk.remove(rename.oldPath)!;
      return const [];
    }
    if (request.hasStorageDeleteRequest()) {
      final path = request.storageDeleteRequest.path;
      calls.add('delete $path');
      final failure = deleteFailure;
      if (failure != null) throw failure;
      disk.remove(path);
      return const [];
    }
    calls.add('unexpected ${request.whichContent()}');
    return const [];
  }

  @override
  bool get isConnected => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test(
    'a save is written beside the file, checked, then renamed over it',
    () async {
      final card = _Card({
        _path: [1, 2, 3],
      });
      await FlipperKeyDictDevice(card).replace(
        _path,
        [4, 5],
        ifMd5: {
          md5Of([1, 2, 3]),
        },
        onRename: () => card.calls.add('onRename'),
      );

      expect(card.calls, [
        'write $_tmp',
        'md5 $_path',
        'onRename',
        'rename $_tmp -> $_path',
      ]);
      expect(card.disk, {
        _path: [4, 5],
      }, reason: 'no temporary file left behind');
    },
  );

  test('any of the MD5s it is given passes the check', () async {
    // The file as read, and as a dictionary app on the Flipper leaves it.
    final card = _Card({
      _path: [1, 10],
    });
    await FlipperKeyDictDevice(card).replace(
      _path,
      [2],
      ifMd5: {
        md5Of([1]),
        md5Of([1, 10]),
      },
    );

    expect(card.disk, {
      _path: [2],
    });
  });

  test('a file that is not there yet is created', () async {
    final card = _Card({});
    await FlipperKeyDictDevice(card).replace(_path, [4], ifMd5: {null});

    expect(card.disk, {
      _path: [4],
    });
  });

  test('a file changed during the upload is left as it was', () async {
    // The check is made after the upload, not before it: an upload restarts
    // by itself after a dropped link, and the Flipper can add a key meanwhile.
    final card = _Card({
      _path: [1],
    });
    card.afterUpload = () => card.disk[_path] = [1, 9];

    await expectLater(
      FlipperKeyDictDevice(card).replace(
        _path,
        [2],
        ifMd5: {
          md5Of([1]),
        },
        onRename: () => card.calls.add('onRename'),
      ),
      throwsA(isA<KeyDictChangedException>()),
    );
    expect(card.disk, {
      _path: [1, 9],
    }, reason: 'untouched, and the temporary file gone');
    expect(card.calls, isNot(contains('rename $_tmp -> $_path')));
    expect(card.calls, isNot(contains('onRename')));
  });

  test('a refused save whose copy cannot be deleted says so', () async {
    final card = _Card({
      _path: [1],
    })..deleteFailure = StateError('no answer');

    await expectLater(
      FlipperKeyDictDevice(card).replace(
        _path,
        [2],
        ifMd5: {
          md5Of([9]),
        },
      ),
      throwsA(
        isA<KeyDictChangedException>().having(
          (e) => e.copyLeft,
          'copyLeft',
          isTrue,
        ),
      ),
    );
    expect(card.disk[_tmp], [2]);
  });

  test(
    'a file created since it was read as missing counts as changed',
    () async {
      final card = _Card({
        _path: [1],
      });

      await expectLater(
        FlipperKeyDictDevice(card).replace(_path, [2], ifMd5: {null}),
        throwsA(isA<KeyDictChangedException>()),
      );
      expect(card.disk, {
        _path: [1],
      });
    },
  );

  test(
    'a rename that found the file still there leaves it as it was',
    () async {
      // An attack held the dictionary open: the remove before the copy failed,
      // and the copy's create-new open waited for the attack, then found it.
      final card = _Card({
        _path: [1],
      })..renameFailure = FlipperRpcStorageExistException(Main());

      await expectLater(
        FlipperKeyDictDevice(card).replace(
          _path,
          [2],
          ifMd5: {
            md5Of([1]),
          },
        ),
        throwsA(isA<FlipperRpcStorageExistException>()),
      );
      expect(card.disk, {
        _path: [1],
      }, reason: 'and the temporary file gone');
      expect(card.calls, isNot(contains('delete $_path')));
    },
  );

  test('any other failed rename keeps the temporary file', () async {
    // The firmware's rename removes the target before it copies, so a copy
    // that failed part-way leaves the temporary file the only whole one.
    final card = _Card({
      _path: [1],
    })..renameFailure = StateError('copy failed');

    await expectLater(
      FlipperKeyDictDevice(card).replace(
        _path,
        [2],
        ifMd5: {
          md5Of([1]),
        },
      ),
      throwsA(isA<StateError>()),
    );
    expect(card.disk[_tmp], [2]);
  });

  test('nothing is sent as foreground', () async {
    // flipperlib sends a foreground request to the Flipper on screen whatever
    // session it was bound to, so a save let go as the user switched Flipper
    // would land on the other one.
    final card = _Card({
      _path: [1],
      '/ext/nfc/assets/mf_classic_dict.nfc': [2],
    });
    final device = FlipperKeyDictDevice(card);

    await device.read(_path);
    await device.read('/ext/nfc/assets/mf_classic_dict.nfc', large: true);
    await device.md5(_path);
    await device.files('/ext/nfc/assets');
    await device.replace(
      _path,
      [3],
      ifMd5: {
        md5Of([1]),
      },
    );
    await device.delete(_path);

    expect(card.priorities, hasLength(greaterThanOrEqualTo(7)));
    expect(card.priorities, isNot(contains(FlipperRequestPriority.foreground)));
  });

  test('a missing file reads as null, not as a failure', () async {
    final device = FlipperKeyDictDevice(_Card({}));
    expect(await device.read(_path), isNull);
    expect(await device.md5(_path), isNull);
    expect(await device.files('/ext/nfc/assets'), isNull);
  });

  test('reads, MD5 in lower case, and files without folders', () async {
    final card = _Card({
      _path: [65, 10],
    });
    final device = FlipperKeyDictDevice(card);

    expect(await device.read(_path), [65, 10]);
    expect(await device.md5(_path), md5Of([65, 10]));
    expect(await device.files('/ext/nfc/assets'), {'mf_classic_dict_user.nfc'});
  });

  group('a Flipper is told from another', () {
    test('over Bluetooth by its address', () {
      expect(
        unitId(link: FlipperLink.ble, id: 'AA:BB', name: 'Flipper A'),
        'ble:AA:BB',
      );
    });

    test('over USB by its serial number, on desktop', () {
      expect(
        unitId(
          link: FlipperLink.usb,
          id: '/dev/ttyACM0',
          name: 'A',
          serialNumber: 'flip_A',
        ),
        'usb:flip_A',
      );
    });

    test('over USB by its product string, on Android', () {
      // The id is vid:pid, the same for every Flipper Zero; the name is the
      // product string, which carries the Flipper's own.
      expect(
        unitId(link: FlipperLink.usb, id: '1155:22336', name: 'Flipper A'),
        'usb:Flipper A',
      );
      expect(
        unitId(link: FlipperLink.usb, id: '1155:22336', name: 'Flipper B'),
        isNot(
          unitId(link: FlipperLink.usb, id: '1155:22336', name: 'Flipper A'),
        ),
      );
    });

    test('over USB with neither, not at all', () {
      // flipperlib's name for a device with no product string.
      expect(
        unitId(
          link: FlipperLink.usb,
          id: '1155:22336',
          name: 'USB VID:0x483 PID:0x5740',
        ),
        isNull,
      );
      expect(
        unitId(
          link: FlipperLink.usb,
          id: '/dev/ttyACM0',
          name: '/dev/ttyACM0',
          serialNumber: '',
        ),
        isNull,
      );
    });
  });

  group('a binding that died is replaced', () {
    test('by a live one to the same Flipper', () {
      expect(
        rebindsTo(wasAlive: false, wasId: 'a', nowAlive: true, nowId: 'a'),
        isTrue,
      );
    });

    test('not by one to another Flipper', () {
      expect(
        rebindsTo(wasAlive: false, wasId: 'a', nowAlive: true, nowId: 'b'),
        isFalse,
      );
    });

    test('not by one that is not live either', () {
      expect(
        rebindsTo(wasAlive: false, wasId: 'a', nowAlive: false, nowId: 'a'),
        isFalse,
      );
    });

    test('not when it named no Flipper', () {
      expect(
        rebindsTo(wasAlive: false, wasId: null, nowAlive: true, nowId: null),
        isFalse,
      );
    });

    test('and one that is live is kept', () {
      expect(
        rebindsTo(wasAlive: true, wasId: 'a', nowAlive: true, nowId: 'a'),
        isFalse,
      );
    });
  });
}
