// A Flipper's storage as the key dictionary tool sees it, and a cache for the
// built-in lists, both in memory.
import 'dart:async';
import 'dart:convert';

import 'package:flipperlib/flipperlib.dart'
    show FlipperRpcStorageAlreadyOpenException, Main;
import 'package:qunleashed/services/key_dicts/built_in_cache.dart';
import 'package:qunleashed/services/key_dicts/key_dict_device.dart';

/// A refusal the firmware gives for a file one of its apps has open.
FlipperRpcStorageAlreadyOpenException alreadyOpen() =>
    FlipperRpcStorageAlreadyOpenException(Main());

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

  /// When set, `replace` waits for it before it lands.
  Completer<void>? holdReplace;

  bool alive = true;

  @override
  bool get isAlive => alive;

  String? text(String path) {
    final bytes = disk[path];
    return bytes == null ? null : utf8.decode(bytes);
  }

  /// Writes [path] as one of the Flipper's own apps would, behind the page's
  /// back.
  void writeBehind(String path, String text) => disk[path] = utf8.encode(text);

  int count(String op) => calls.where((c) => c.startsWith('$op ')).length;

  Future<void> _call(String op, String path) async {
    calls.add('$op $path');
    await Future<void>.value();
    final failure = failNext.remove('$op $path');
    if (failure != null) throw failure;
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
        if (path.substring(0, path.lastIndexOf('/')) == directory)
          path.substring(path.lastIndexOf('/') + 1),
    };
    return names.isEmpty ? null : names;
  }

  @override
  Future<void> replace(String path, List<int> bytes) async {
    await _call('replace', path);
    final hold = holdReplace;
    if (hold != null) await hold.future;
    disk[path] = List.of(bytes);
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
