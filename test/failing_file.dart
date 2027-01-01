import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

/// A real file, of which the system refuses some of what is asked.
class FailingFile extends Fake implements io.File {
  FailingFile(this._file, {this.room, this.locked, this.mapped = false});

  final io.File _file;

  /// The most bytes the disk has for it.
  final int? room;

  /// The byte that another program has locked: it can be read, not written.
  final int? locked;

  /// Another program has it mapped into its memory, so it cannot be made
  /// shorter. As on Windows.
  final bool mapped;

  @override
  Future<bool> exists() => _file.exists();

  @override
  Uint8List readAsBytesSync() => _file.readAsBytesSync();

  @override
  Future<String> readAsString({Encoding encoding = utf8}) =>
      _file.readAsString(encoding: encoding);

  @override
  io.RandomAccessFile openSync({io.FileMode mode = io.FileMode.read}) =>
      _FailingHandle(_file.openSync(mode: mode), this);

  /// Empties the file and then fails, as it does on a full disk. Here so that a
  /// test fails for that when something saves this way.
  @override
  void writeAsBytesSync(
    List<int> bytes, {
    io.FileMode mode = io.FileMode.write,
    bool flush = false,
  }) {
    final out = openSync(mode: mode);
    try {
      out.writeFromSync(bytes);
    } finally {
      out.closeSync();
    }
  }

  /// Empties the file and then fails, like [writeAsBytesSync].
  @override
  Future<io.File> writeAsString(
    String contents, {
    io.FileMode mode = io.FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) async {
    writeAsBytesSync(encoding.encode(contents), mode: mode, flush: flush);
    return this;
  }
}

/// A disk that has room for only [room] bytes of the file at [path]. Other files
/// have no limit.
final class FullDisk extends io.IOOverrides {
  FullDisk(this.path, {required this.room});

  final String path;
  final int room;

  @override
  io.File createFile(String path) {
    final file = super.createFile(path);
    return path == this.path ? FailingFile(file, room: room) : file;
  }
}

class _FailingHandle extends Fake implements io.RandomAccessFile {
  _FailingHandle(this._out, this._file);

  final io.RandomAccessFile _out;
  final FailingFile _file;

  @override
  int lengthSync() => _out.lengthSync();

  @override
  void setPositionSync(int position) => _out.setPositionSync(position);

  @override
  Uint8List readSync(int count) => _out.readSync(count);

  @override
  void flushSync() => _out.flushSync();

  @override
  void closeSync() => _out.closeSync();

  @override
  void truncateSync(int length) {
    if (_file.mapped && length < _out.lengthSync()) _refuse('mapped');
    _out.truncateSync(length);
  }

  /// Writes what there is room for before it fails, as a disk does.
  @override
  void writeFromSync(List<int> buffer, [int start = 0, int? end]) {
    final position = _out.positionSync();
    final last = end ?? buffer.length;
    final locked = _file.locked;
    if (locked != null &&
        position <= locked &&
        locked < position + last - start) {
      _refuse('locked');
    }
    final room = _file.room;
    final fits = room == null ? last : start + room - position;
    _out.writeFromSync(buffer, start, last < fits ? last : fits);
    if (last > fits) _refuse('No space left on device');
  }

  Never _refuse(String why) =>
      throw io.FileSystemException('failed', '', io.OSError(why, 28));
}
