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
/// upper and lower case, `/any` is `/ext`, `/int` is its folder `.int`, a write
/// empties the file that is there, and a rename deletes it first
/// (`storage_common_rename`).
class CardFlipper with FlipperRpcFake, ArchiveRpcFake {
  CardFlipper(this.files);

  /// What each file holds, by its path in `/ext`. A folder is there when a file
  /// is in it.
  final Map<String, String> files;

  /// Paths it gives no answer about, to a listing or a stat.
  final silent = <String>{};

  /// The renames asked for, as `/ext/a.txt > /ext/b.txt`.
  final renames = <String>[];

  /// How often a file was written.
  int writes = 0;

  String _onCard(String path) {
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

  Iterable<String> _under(String folder) {
    final prefix = '${_onCard(folder)}/'.toLowerCase();
    return files.keys.where((f) => f.toLowerCase().startsWith(prefix));
  }

  bool _there(String path) => _file(path) != null || _under(path).isNotEmpty;

  FlipperRpcStorageNotExistException _missing() =>
      FlipperRpcStorageNotExistException(
        Main()..commandStatus = CommandStatus.ERROR_STORAGE_NOT_EXIST,
      );

  void _speak(String path) {
    if (silent.contains(path)) throw StateError('no answer about $path');
  }

  List<fl.File> _list(String folder) {
    if (folder == '/') return [dir('any'), dir('int'), dir('ext')];
    if (!_there(folder)) throw _missing();
    final start = _onCard(folder).length + 1;
    final folders = <String>{};
    final found = <fl.File>[];
    for (final path in _under(folder)) {
      final [name, ...rest] = path.substring(start).split('/');
      if (rest.isEmpty) {
        found.add(tag(name, size: files[path]!.length));
      } else if (folders.add(name)) {
        found.add(dir(name));
      }
    }
    return found;
  }

  void _rename(String from, String to) {
    renames.add('$from > $to');
    final file = _file(from);
    if (_onCard(from) == _onCard(to)) {
      // It knows the two for one by `/int`, and does nothing. By `/any` it
      // takes them for two: the file "there" goes, and nothing is left to copy.
      if (from.startsWith('/any/') == to.startsWith('/any/')) return;
      files.remove(file);
      throw StateError('ERROR_STORAGE_NOT_EXIST');
    }
    if (file != null) {
      final body = files.remove(file)!;
      files
        ..remove(_file(to))
        ..[_onCard(to)] = body;
      return;
    }
    if (!_there(from)) throw _missing();
    if (_there(to) || '$to/'.startsWith('$from/')) {
      throw StateError('ERROR_STORAGE_INVALID_NAME');
    }
    for (final path in _under(from).toList()) {
      files[_onCard(to) + path.substring(_onCard(from).length)] = files.remove(
        path,
      )!;
    }
  }

  @override
  List<Main> framesFor(Main request) {
    if (request.hasStorageListRequest()) {
      final path = request.storageListRequest.path;
      _speak(path);
      return [
        Main(storageListResponse: ListResponse()..file.addAll(_list(path))),
      ];
    }
    if (request.hasStorageStatRequest()) {
      final path = request.storageStatRequest.path;
      _speak(path);
      if (!_there(path)) throw _missing();
    } else if (request.hasStorageRenameRequest()) {
      final RenameRequest(:oldPath, :newPath) = request.storageRenameRequest;
      _rename(oldPath, newPath);
    } else if (request.hasStorageReadRequest()) {
      return [contentsOf(files[_file(request.storageReadRequest.path)]!)];
    } else if (request.hasStorageMd5sumRequest()) {
      final body = files[_file(request.storageMd5sumRequest.path)]!;
      return [
        Main(
          storageMd5sumResponse: Md5sumResponse(
            md5sum: md5.convert(utf8.encode(body)).toString(),
          ),
        ),
      ];
    } else if (request.hasStorageDeleteRequest()) {
      final path = request.storageDeleteRequest.path;
      files.remove(_file(path));
      _under(path).toList().forEach(files.remove);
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
    String? path;
    final body = <int>[];
    await send((frame) async {
      path = frame.storageWriteRequest.path;
      body.addAll(frame.storageWriteRequest.file.data);
    });
    if (_file(path!) == null && _there(path!)) {
      throw StateError('ERROR_STORAGE_INVALID_NAME');
    }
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
