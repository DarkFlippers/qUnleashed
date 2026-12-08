// The copy of a built-in key dictionary kept on this device: served only
// while it still has the MD5 it is named by.
import 'dart:io' as io;

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/key_dicts/built_in_cache.dart';
import 'package:qunleashed/services/key_dicts/key_dict_device.dart';

void main() {
  late io.Directory root;
  late FileBuiltInDictCache cache;

  setUp(() async {
    root = await io.Directory.systemTemp.createTemp('key_dict_cache_');
    cache = FileBuiltInDictCache(root: () async => root);
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  final bytes = 'A0A1A2A3A4A5\n'.codeUnits;
  final md5 = md5Of(bytes);

  io.File copyOf(String name) => io.File(
    '${root.path}${io.Platform.pathSeparator}key_dict_cache'
    '${io.Platform.pathSeparator}$name',
  );

  test('what is put is got back, under its MD5', () async {
    await cache.put(md5, bytes);

    expect(await cache.get(md5), bytes);
    expect(copyOf('$md5.part').existsSync(), isFalse, reason: 'renamed');
  });

  test('nothing kept reads as nothing', () async {
    expect(await cache.get(md5), isNull);
  });

  test(
    'a copy that no longer matches its MD5 is not served, and goes',
    () async {
      // Cut short by a full disk, say: served, it would be the built-in list
      // short of keys until the firmware changed.
      await cache.put(md5, bytes);
      copyOf(md5).writeAsBytesSync(bytes.sublist(0, 6));

      expect(await cache.get(md5), isNull);
      expect(copyOf(md5).existsSync(), isFalse);
    },
  );

  test('a name that is not an MD5 is never a path', () async {
    await cache.put('../escape', bytes);

    expect(await cache.get('../escape'), isNull);
    expect(io.File('${root.path}/escape').existsSync(), isFalse);
  });
}
