// A Flipper's storage as the key dictionary tool sees it, and a cache for the
// built-in lists, both in memory.
import 'dart:async';
import 'dart:convert';

import 'package:flipperlib/flipperlib.dart'
    show
        FlipperRpcStorageAlreadyOpenException,
        FlipperRpcStorageExistException,
        Main;
import 'package:qunleashed/components/path.dart' show basename, dirname;
import 'package:qunleashed/services/key_dicts/built_in_cache.dart';
import 'package:qunleashed/services/key_dicts/key_dict_device.dart';

/// The firmware's refusal to delete a file one of its apps has open - the
/// only request it refuses for that. Any other waits for the file to close.
FlipperRpcStorageAlreadyOpenException alreadyOpen() =>
    FlipperRpcStorageAlreadyOpenException(Main());

/// What a request on a file one of the Flipper's apps has open - an attack
/// working through it - comes back as: no answer before the client's timeout.
/// The firmware's open waits for the file to close (`storage_file_open`).
TimeoutException noAnswer() => TimeoutException('RPC timeout');

/// The rename's refusal when an app opened the dictionary between the MD5
/// check and the rename: its remove failed, and its copy found the file there.
FlipperRpcStorageExistException stillThere() =>
    FlipperRpcStorageExistException(Main());

/// What a request that was out when the link went fails with: at once, while
/// the session still reads as alive.
class FakeLinkDrop implements Exception {
  const FakeLinkDrop();
}

class FakeKeyDictDevice implements KeyDictDevice {
  FakeKeyDictDevice([Map<String, String> files = const {}])
    : disk = {
        for (final entry in files.entries) entry.key: utf8.encode(entry.value),
      };

  /// The card, by path.
  final Map<String, List<int>> disk;

  /// Every request, as `op path`, in the order it was made.
  final List<String> calls = [];

  /// Thrown by the next request whose `op path` it names, once.
  final Map<String, Object> failNext = {};

  /// When set, `replace` waits for it before it lands - the upload under way.
  /// Its MD5 check is made after the wait, as the real one is made after the
  /// upload.
  Completer<void>? holdReplace;

  /// Thrown by the next request whose `op path` it names, once, after the
  /// request has done what it was asked: a write that landed and whose answer
  /// was lost.
  final Map<String, Object> failAfter = {};

  /// Thrown by the next `replace` of the path it names, once, after its
  /// rename went out and before it touched the file - a test then leaves the
  /// file as the rename did. The copy beside it stays, as the firmware leaves
  /// it - except after a [FlipperRpcStorageExistException], when
  /// `FlipperKeyDictDevice.replace` deletes it, unless [discardFails].
  final Map<String, Object> failInRename = {};

  /// Thrown by the next `replace` of the path it names, once, after its
  /// upload and in place of the MD5 check's answer - what an attack holding
  /// the file open does. The copy is left beside the untouched file.
  final Map<String, Object> failAtCheck = {};

  /// When set, a `replace` refused leaves its copy beside it, as
  /// `FlipperKeyDictDevice._discard` does when its delete fails.
  bool discardFails = false;

  bool alive = true;

  @override
  bool get isAlive => alive;

  @override
  bool isLinkDrop(Object error) => error is FakeLinkDrop;

  String? text(String path) {
    final bytes = disk[path];
    return bytes == null ? null : utf8.decode(bytes);
  }

  /// Writes [path] as one of the Flipper's own apps would, behind the page's
  /// back.
  void writeBehind(String path, String text) => disk[path] = utf8.encode(text);

  /// A file's path as the folder listing spells it, where it differs from
  /// the one it is read by - as FAT allows.
  final listedAs = <String, String>{};

  int count(String op) => calls.where((c) => c.startsWith('$op ')).length;

  /// How many times [op] was asked of [path].
  int countOf(String op, String path) =>
      calls.where((c) => c == '$op $path').length;

  /// Called with each request as it is made, before it is answered: for a
  /// test that has the link go while one is out.
  void Function(String op, String path)? onCall;

  Future<void> _call(String op, String path) async {
    calls.add('$op $path');
    onCall?.call(op, path);
    await Future<void>.value();
    final failure = failNext.remove('$op $path');
    if (failure != null) throw failure;
    // What a request bound to a session that has gone does.
    if (!alive) throw StateError('no session');
  }

  @override
  Future<List<int>?> read(String path, {bool large = false}) async {
    await _call(large ? 'readLarge' : 'read', path);
    return disk[path];
  }

  @override
  Future<String?> md5(String path) async {
    await _call('md5', path);
    final bytes = disk[path];
    return bytes == null ? null : md5Of(bytes);
  }

  @override
  Future<Set<String>?> files(String directory) async {
    await _call('files', directory);
    final names = {
      for (final path in disk.keys)
        if (dirname(path) == directory) basename(listedAs[path] ?? path),
    };
    return names.isEmpty ? null : names;
  }

  @override
  Future<void> replace(
    String path,
    List<int> bytes, {
    required Set<String?> ifMd5,
    void Function()? onRename,
  }) async {
    await _call('replace', path);
    final hold = holdReplace;
    if (hold != null) await hold.future;
    // The upload, over any copy already there.
    disk['$path.tmp'] = List.of(bytes);
    final atCheck = failAtCheck.remove(path);
    if (atCheck != null) throw atCheck;
    final current = disk[path];
    if (!ifMd5.contains(current == null ? null : md5Of(current))) {
      // `FlipperKeyDictDevice.replace` deletes the copy it wrote, and says
      // when that delete fails.
      if (discardFails) throw KeyDictChangedException(path, copyLeft: true);
      disk.remove('$path.tmp');
      throw KeyDictChangedException(path);
    }
    onRename?.call();
    final inRename = failInRename.remove(path);
    if (inRename != null) {
      // The copy stays, as the firmware leaves it - but after the copy's
      // refusal `FlipperKeyDictDevice.replace` deletes it, unless that
      // delete fails.
      if (inRename is FlipperRpcStorageExistException && !discardFails) {
        disk.remove('$path.tmp');
      }
      throw inRename;
    }
    disk[path] = List.of(bytes);
    // The rename consumes the copy written beside the file.
    disk.remove('$path.tmp');
    final after = failAfter.remove('replace $path');
    if (after != null) throw after;
  }

  @override
  Future<void> delete(String path) async {
    await _call('delete', path);
    disk.remove(path);
  }
}

class FakeBuiltInCache implements BuiltInDictCache {
  final Map<String, List<int>> entries = {};
  int gets = 0;
  int puts = 0;

  @override
  Future<List<int>?> get(String md5) async {
    gets++;
    return entries[md5];
  }

  @override
  Future<void> put(String md5, List<int> bytes) async {
    puts++;
    entries[md5] = bytes;
  }
}
