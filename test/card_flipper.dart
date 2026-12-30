import 'dart:convert';

import 'package:crypto/crypto.dart' show md5;
import 'package:flipperlib/flipperlib.dart' hide File;
import 'package:flipperlib/flipperlib.dart' as fl show File;
import 'package:qunleashed/components/path.dart';

import 'archive_fakes.dart';

/// A Flipper whose SD card holds real files, so a test can ask what is left on
/// it rather than what was sent.
///
/// It keeps the firmware's rules that lose files: a name is the same file in
/// upper and lower case, and with dots or spaces after it (`create_name` in
/// `ff.c`), `/any` is `/ext`, `/int` is its folder `.int`, a write
/// empties the file that is there, and a rename deletes it first
/// (`storage_common_rename`). A name that is not ASCII is not listed, and a
/// folder that holds something is deleted only when told to with all in it.
/// Nothing is written or made in a folder that is not there. A rename does not
/// check that.
///
/// It renames no folders. One loss is not copied: renaming `/any/a` to `/ext/a`
/// deletes the only copy on a Flipper, and here the file stays.
class CardFlipper with FlipperRpcFake, ArchiveRpcFake {
  CardFlipper(this.files);

  /// What each file holds, by its path in `/ext`. The folders it is in are
  /// there too.
  final Map<String, String> files;

  /// Folders that are there without a file in them, by their path in `/ext`.
  /// The folder of a file that was deleted or renamed is added.
  final folders = <String>{};

  /// Paths it gives no answer about, to a listing or a stat.
  final silent = <String>{};

  /// The renames asked for, as `/ext/a.txt > /ext/b.txt`.
  final renames = <String>[];

  /// How often a file was written.
  int writes = 0;

  String _onCard(String asked) {
    final path = [
      for (final name in asked.split('/'))
        name.replaceFirst(RegExp(r'[. ]+$'), ''),
    ].join('/');
    for (final (alias, folder) in [('/any', '/ext'), ('/int', '/ext/.int')]) {
      if (path == alias || path.startsWith('$alias/')) {
        return '$folder${path.substring(alias.length)}';
      }
    }
    return path;
  }

  String? _file(String path) {
    final wanted = _onCard(path).toLowerCase();
    return files.keys.where((f) => f.toLowerCase() == wanted).firstOrNull;
  }

  /// The files and the [folders] in [folder], at any depth.
  Iterable<String> _under(String folder) {
    final prefix = '${_onCard(folder)}/'.toLowerCase();
    return files.keys
        .followedBy(folders)
        .where((f) => f.toLowerCase().startsWith(prefix));
  }

  String? _emptyFolder(String path) {
    final wanted = _onCard(path).toLowerCase();
    return folders.where((f) => f.toLowerCase() == wanted).firstOrNull;
  }

  /// Whether there is a file or a folder at [path].
  bool has(String path) =>
      _onCard(path) == '/ext' ||
      _file(path) != null ||
      _emptyFolder(path) != null ||
      _under(path).isNotEmpty;

  String? _take(String path) {
    final file = _file(path);
    if (file != null) folders.add(dirname(file));
    return files.remove(file);
  }

  FlipperRpcStorageNotExistException _missing() =>
      FlipperRpcStorageNotExistException(
        Main()..commandStatus = CommandStatus.ERROR_STORAGE_NOT_EXIST,
      );

  String _md5Of(String body) => md5.convert(utf8.encode(body)).toString();

  void _speak(String path) {
    if (silent.contains(path)) throw StateError('no answer about $path');
  }

  List<fl.File> _list(String folder, {required bool withMd5}) {
    if (folder == '/') return [dir('any'), dir('int'), dir('ext')];
    if (!has(folder)) throw _missing();
    final start = _onCard(folder).length + 1;
    final folders = <String>{};
    final found = <fl.File>[];
    for (final path in _under(folder)) {
      final [name, ...rest] = path.substring(start).split('/');
      if (name.codeUnits.any((c) => c > 127)) continue;
      if (rest.isEmpty && files.containsKey(path)) {
        final file = tag(name, size: files[path]!.length);
        if (withMd5) file.md5sum = _md5Of(files[path]!);
        found.add(file);
      } else if (folders.add(name)) {
        found.add(dir(name));
      }
    }
    return found;
  }

  void _rename(String from, String to) {
    renames.add('$from > $to');
    final body = _take(from);
    if (body == null) throw _missing();
    files
      ..remove(_file(to))
      ..[_onCard(to)] = body;
  }

  @override
  List<Main> framesFor(Main request) {
    if (request.hasStorageListRequest()) {
      final ListRequest(:path, :includeMd5) = request.storageListRequest;
      _speak(path);
      final found = _list(path, withMd5: includeMd5);
      return [Main(storageListResponse: ListResponse()..file.addAll(found))];
    }
    if (request.hasStorageStatRequest()) {
      final path = request.storageStatRequest.path;
      _speak(path);
      if (!has(path)) throw _missing();
    } else if (request.hasStorageRenameRequest()) {
      final RenameRequest(:oldPath, :newPath) = request.storageRenameRequest;
      _rename(oldPath, newPath);
    } else if (request.hasStorageReadRequest()) {
      return [contentsOf(files[_file(request.storageReadRequest.path)]!)];
    } else if (request.hasStorageMd5sumRequest()) {
      final body = files[_file(request.storageMd5sumRequest.path)]!;
      return [
        Main(storageMd5sumResponse: Md5sumResponse(md5sum: _md5Of(body))),
      ];
    } else if (request.hasStorageDeleteRequest()) {
      final DeleteRequest(:path, :recursive) = request.storageDeleteRequest;
      final inside = _under(path).toList();
      if (inside.isNotEmpty && !recursive) {
        throw StateError('ERROR_STORAGE_DIR_NOT_EMPTY');
      }
      _take(path);
      folders.remove(_emptyFolder(path));
      inside
        ..forEach(files.remove)
        ..forEach(folders.remove);
    } else if (request.hasStorageMkdirRequest()) {
      final path = _onCard(request.storageMkdirRequest.path);
      if (has(path)) {
        throw FlipperRpcStorageExistException(
          Main()..commandStatus = CommandStatus.ERROR_STORAGE_EXIST,
        );
      }
      // The root is no folder of the card, and nothing can be made there.
      if (!path.startsWith('/ext/')) {
        throw StateError('ERROR_STORAGE_INVALID_NAME');
      }
      if (!has(dirname(path))) throw _missing();
      folders.add(path);
    }
    return const [];
  }

  @override
  Future<List<Main>> callRpcFramesMulti(
    Future<void> Function(Future<void> Function(Main frame) sendFrame) send, {
    Duration timeout = const Duration(seconds: 60),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
  }) async {
    onWrite?.call();
    String? path;
    final body = <int>[];
    await send((frame) async {
      path = frame.storageWriteRequest.path;
      body.addAll(frame.storageWriteRequest.file.data);
    });
    if (_file(path!) == null && has(path!)) {
      throw StateError('ERROR_STORAGE_INVALID_NAME');
    }
    if (!has(dirname(path!))) throw _missing();
    writes++;
    files[_file(path!) ?? _onCard(path!)] = utf8.decode(body);
    return const [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// What [card] holds in [folder], by name.
Map<String, String> held(CardFlipper card, String folder) => {
  for (final MapEntry(:key, :value) in card.files.entries)
    if (dirname(key) == folder) basename(key): value,
};
