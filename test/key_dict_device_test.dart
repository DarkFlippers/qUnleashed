// FlipperKeyDictDevice over a fake client: which requests a save sends, in
// which order, and what a missing file reads as.
//
// The order is the point. The firmware's storage write truncates its target
// on the first frame, so a save that wrote the dictionary in place and then
// lost the link would leave the user with neither the old keys nor the new.
import 'package:flipperlib/flipperlib.dart' hide DateTime, File;
import 'package:flipperlib/flipperlib.dart' as fl show File;
import 'package:flutter_test/flutter_test.dart';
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

  /// Frames written so far to each path, joined.
  final Map<String, List<int>> _writing = {};

  /// Answer a rename onto an existing file the way a firmware that does not
  /// rename over one would.
  bool refuseRenameOver = false;

  /// Thrown by the next rename.
  Object? renameFailure;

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
    await send((frame) async {
      final write = frame.storageWriteRequest;
      if (!_writing.containsKey(write.path)) calls.add('write ${write.path}');
      (_writing[write.path] ??= []).addAll(write.file.data);
      if (!frame.hasNext) disk[write.path] = _writing.remove(write.path)!;
    });
    return const [];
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
      if (refuseRenameOver && disk.containsKey(rename.newPath)) {
        throw FlipperRpcStorageExistException(Main());
      }
      disk[rename.newPath] = disk.remove(rename.oldPath)!;
      return const [];
    }
    if (request.hasStorageDeleteRequest()) {
      final path = request.storageDeleteRequest.path;
      calls.add('delete $path');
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
  test('a save is written beside the file, then renamed over it', () async {
    final card = _Card({
      _path: [1, 2, 3],
    });
    await FlipperKeyDictDevice(card).replace(_path, [4, 5]);

    expect(card.calls, ['write $_tmp', 'rename $_tmp -> $_path']);
    expect(card.disk, {
      _path: [4, 5],
    }, reason: 'no temporary file left behind');
  });

  test(
    'a firmware that will not rename over a file gets it deleted first',
    () async {
      final card = _Card({
        _path: [1],
      })..refuseRenameOver = true;
      await FlipperKeyDictDevice(card).replace(_path, [2]);

      expect(card.calls, [
        'write $_tmp',
        'rename $_tmp -> $_path',
        'delete $_path',
        'rename $_tmp -> $_path',
      ]);
      expect(card.disk, {
        _path: [2],
      });
    },
  );

  test('a file the Flipper has open is refused and left as it was', () async {
    final card = _Card({
      _path: [1],
    })..renameFailure = FlipperRpcStorageAlreadyOpenException(Main());

    await expectLater(
      FlipperKeyDictDevice(card).replace(_path, [2]),
      throwsA(isA<FlipperRpcStorageAlreadyOpenException>()),
    );
    expect(card.disk[_path], [1]);
    expect(card.calls, isNot(contains('delete $_path')));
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
}
