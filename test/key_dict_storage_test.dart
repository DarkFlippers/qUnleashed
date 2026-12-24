import 'dart:convert';

import 'package:flipperlib/flipperlib.dart'
    show FlipperRpcStorageNotExistException, Main;
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/storage/key_dict_storage.dart';
import 'package:qunleashed/services/telemetry/scrub.dart';

import 'kept_lines.dart';

Future<List<int>> _notExist(String path) async =>
    throw FlipperRpcStorageNotExistException(Main());

Future<void> _noWrite(String path, List<int> data) async {}

void main() {
  _backupGroup();
  _normalisationGroup();
  _widthGroup();
  _repairGroup();
  _unreadableCopyGroup();
  group('KeyDictStorage', () {
    test('load rethrows a real user-dict read error (data-loss guard)', () async {
      // A transient (non-missing-file) read failure of the user dict must abort
      // — otherwise upload() would overwrite it with a truncated set.
      final storage = KeyDictStorage.withSeams(
        paths: mfClassicKeyDict,
        reader: (path) async {
          if (path == mfClassicKeyDict.user) throw Exception('transient read');
          return const [];
        },
        writer: _noWrite,
      );
      await expectLater(storage.load(), throwsA(isA<Exception>()));
    });

    test('load twice reads once and writes the file back unchanged', () async {
      // One instance is one snapshot. Appending on a second load was how the
      // write-back came to carry every line twice - 1000 keys, then 2001, then
      // 4003 - and the caller that reached it did so on every "Run again".
      final device = _device({
        mfClassicKeyDict.user: 'A0A1A2A3A4A5\nB0B1B2B3B4B5\n',
      });
      var reads = 0;
      final storage = KeyDictStorage.withSeams(
        paths: mfClassicKeyDict,
        reader: (path) async {
          if (path == mfClassicKeyDict.user) reads++;
          return device.reader(path);
        },
        writer: device.writer,
        deleter: device.deleter,
      );

      await storage.load();
      await storage.load();
      expect(reads, 1, reason: 'the second load touches no device');

      expect(storage.registerKey('C0C1C2C3C4C5'), isTrue);
      await storage.upload();

      expect(device.files[mfClassicKeyDict.user]!.trim().split('\n'), [
        'A0A1A2A3A4A5',
        'B0B1B2B3B4B5',
        'C0C1C2C3C4C5',
      ], reason: 'each line once, with the new key appended');
    });

    test('load treats a missing file as empty (first run works)', () async {
      final storage = KeyDictStorage.withSeams(
        paths: mfClassicKeyDict,
        reader: _notExist,
        writer: _noWrite,
      );
      await storage.load(); // must not throw
      // Loaded as empty, so any key is new, not a duplicate.
      expect(storage.registerKey('FFFFFFFFFFFF'), isTrue);
    });

    test(
      'optional system-dict read failure degrades to empty (no throw)',
      () async {
        final storage = KeyDictStorage.withSeams(
          paths: mfClassicKeyDict,
          reader: (path) async {
            if (path == mfClassicKeyDict.system) {
              throw Exception('system dict read');
            }
            throw FlipperRpcStorageNotExistException(
              Main(),
            ); // user dict absent
          },
          writer: _noWrite,
        );
        await storage.load(); // system-dict failure is swallowed
      },
    );

    test(
      'registerKey reports new vs already-known (drives the live tag)',
      () async {
        final storage = KeyDictStorage.withSeams(
          paths: mfClassicKeyDict,
          reader: (path) async {
            if (path == mfClassicKeyDict.user) {
              return utf8.encode('A0A1A2A3A4A5\n');
            }
            if (path == mfClassicKeyDict.system) {
              return utf8.encode('FFFFFFFFFFFF\n');
            }
            return const <int>[];
          },
          writer: _noWrite,
        );
        await storage.load();

        // A key already in the user or system dict is not new.
        expect(storage.registerKey('A0A1A2A3A4A5'), isFalse);
        expect(storage.registerKey('FFFFFFFFFFFF'), isFalse);
        // A genuinely unseen key is new.
        expect(storage.registerKey('B0B1B2B3B4B5'), isTrue);
      },
    );

    test('upload propagates a write failure (no false success)', () async {
      final storage = KeyDictStorage.withSeams(
        paths: mfClassicKeyDict,
        reader: _notExist,
        writer: (path, data) async => throw Exception('disk full'),
      );
      await storage.load();
      storage.registerKey('A0A1A2A3A4A5');
      await expectLater(storage.upload(), throwsA(isA<Exception>()));
    });

    test(
      'upload preserves existing keys and returns only the new ones',
      () async {
        final written = <String, String>{};
        final storage = KeyDictStorage.withSeams(
          paths: mfClassicKeyDict,
          reader: (path) async => path == mfClassicKeyDict.user
              ? utf8.encode('A0A1A2A3A4A5\n')
              : const [],
          writer: (path, data) async => written[path] = utf8.decode(data),
        );
        await storage.load(); // seeds the user dict with the existing key
        storage.registerKey('A0A1A2A3A4A5'); // duplicate of the existing key
        storage.registerKey('B0B1B2B3B4B5'); // new key

        final added = await storage.upload();
        expect(added, ['B0B1B2B3B4B5']); // only the new key is reported
        // The whole set (existing + new) is written back — existing not lost.
        expect(written[mfClassicKeyDict.user], contains('A0A1A2A3A4A5'));
        expect(written[mfClassicKeyDict.user], contains('B0B1B2B3B4B5'));
      },
    );
  });
}

/// The dictionary is rewritten whole, and the firmware truncates the file on
/// the write's first frame. A write that then fails leaves the user with
/// neither their old keys nor the new ones - which is worse than the run
/// failing, because what is lost was collected over months.
void _backupGroup() {
  group('upload keeps what it is about to overwrite', () {
    test('copies the existing dictionary before writing', () async {
      final writes = <String>[];
      final storage = KeyDictStorage.withSeams(
        paths: mfClassicKeyDict,
        reader: (path) async => path == mfClassicKeyDict.user
            ? utf8.encode('AAAAAAAAAAAA\n')
            : const <int>[],
        writer: (path, data) async => writes.add(path),
        deleter: (path) async => writes.add('deleted $path'),
      );
      await storage.load();
      storage.registerKey('BBBBBBBBBBBB');

      await storage.upload();

      expect(writes, [
        mfClassicKeyDict.backup,
        mfClassicKeyDict.user,
        'deleted ${mfClassicKeyDict.backup}',
      ], reason: 'the copy has to be made first and cleared only on success');
      expect(storage.backup, KeyDictBackup.none);
    });

    test('leaves the copy behind when the write fails', () async {
      final written = <String, List<int>>{};
      final storage = KeyDictStorage.withSeams(
        paths: mfClassicKeyDict,
        reader: (path) async => path == mfClassicKeyDict.user
            ? utf8.encode('AAAAAAAAAAAA\n')
            : const <int>[],
        writer: (path, data) async {
          if (path == mfClassicKeyDict.user) throw Exception('card full');
          written[path] = data;
        },
      );
      await storage.load();
      storage.registerKey('BBBBBBBBBBBB');

      await expectLater(storage.upload(), throwsA(isA<Exception>()));

      expect(storage.backup, KeyDictBackup.kept);
      expect(
        utf8.decode(written[mfClassicKeyDict.backup]!),
        contains('AAAAAAAAAAAA'),
        reason: 'the copy must hold the keys that were there before',
      );
    });

    test('does not copy when there is nothing to lose', () async {
      final writes = <String>[];
      final storage = KeyDictStorage.withSeams(
        paths: mfClassicKeyDict,
        reader: _notExist,
        writer: (path, data) async => writes.add(path),
      );
      await storage.load();
      storage.registerKey('BBBBBBBBBBBB');

      await storage.upload();

      expect(writes, [mfClassicKeyDict.user]);
    });
  });
}

/// The dictionary is a text file people edit. What comes out of it has to match
/// what the app puts in, or the same key is both "already known" and "new".
void _normalisationGroup() {
  group('dictionary lines are normalised', () {
    test('a lowercase entry is not re-added in upper case', () async {
      final written = <String>[];
      final storage = KeyDictStorage.withSeams(
        paths: mfClassicKeyDict,
        reader: (path) async => path == mfClassicKeyDict.user
            ? utf8.encode('a0a1a2a3a4a5\n')
            : const <int>[],
        writer: (path, data) async => written.add(utf8.decode(data)),
      );
      await storage.load();

      expect(
        storage.registerKey('A0A1A2A3A4A5'),
        isFalse,
        reason: 'the card already has this key, in the other case',
      );
      expect(await storage.upload(), isEmpty);
      expect(
        written,
        isEmpty,
        reason: 'nothing changed, so nothing is written',
      );
    });

    test('a CRLF dictionary is still usable', () async {
      final storage = KeyDictStorage.withSeams(
        paths: mfClassicKeyDict,
        reader: (path) async => path == mfClassicKeyDict.user
            ? utf8.encode('A0A1A2A3A4A5\r\nFFFFFFFFFFFF\r\n')
            : const <int>[],
        writer: (path, data) async {},
      );
      await storage.load();

      expect(storage.knownKeys, containsAll(['A0A1A2A3A4A5', 'FFFFFFFFFFFF']));
    });

    // The check over these stops at the first match, and the keys a run
    // recovers are saved to the user dictionary: the next run's nonces mostly
    // open with those, so they go before the stock list rather than after it.
    test('lists the user dictionary before the stock one', () async {
      final storage = KeyDictStorage.withSeams(
        paths: mfClassicKeyDict,
        reader: (path) async => utf8.encode(
          path == mfClassicKeyDict.system
              ? 'FFFFFFFFFFFF\nA0A1A2A3A4A5\nD3F7D3F7D3F7\n'
              : path == mfClassicKeyDict.user
              ? 'AAC6911E87EC\nA0A1A2A3A4A5\n'
              : '',
        ),
        writer: (path, data) async {},
      );
      await storage.load();

      expect(storage.knownKeys.toList(), [
        'AAC6911E87EC',
        'A0A1A2A3A4A5',
        'FFFFFFFFFFFF',
        'D3F7D3F7D3F7',
      ]);
    });
  });
}

/// A device holding [files], recording every write.
({
  Future<List<int>> Function(String) reader,
  Future<void> Function(String, List<int>) writer,
  Future<void> Function(String) deleter,
  Map<String, String> files,
  List<String> writes,
  List<String> deletes,
})
_device(Map<String, String> files) {
  final writes = <String>[];
  final deletes = <String>[];
  return (
    reader: (String path) async {
      final body = files[path];
      if (body == null) throw FlipperRpcStorageNotExistException(Main());
      return utf8.encode(body);
    },
    writer: (String path, List<int> data) async {
      writes.add(path);
      files[path] = utf8.decode(data);
    },
    deleter: (String path) async {
      deletes.add(path);
      files.remove(path);
    },
    files: files,
    writes: writes,
    deletes: deletes,
  );
}

/// The two copy states that are not "a readable copy is sitting there", both of
/// which used to be indistinguishable from "there is no copy" and both of which
/// end with the user's keys gone and the run reporting success.
void _unreadableCopyGroup() {
  group('a copy that could not be read', () {
    test('is not overwritten with the file that replaced it', () async {
      // The destruction sequence _repairGroup covers, reached through a
      // transient read error rather than through a readable copy. Treating
      // "could not read" as "not there" overwrites the copy with the truncated
      // file and then deletes it, and nothing on screen says so.
      final device = _device({
        mfClassicKeyDict.user: 'A0A1A2A3A4A5\n',
        mfClassicKeyDict.backup: 'A0A1A2A3A4A5\nB0B1B2B3B4B5\nMY SPARE KEY\n',
      });
      final storage = KeyDictStorage.withSeams(
        paths: mfClassicKeyDict,
        reader: (path) async {
          if (path == mfClassicKeyDict.backup) {
            throw Exception('copy unreadable this time');
          }
          return device.reader(path);
        },
        writer: device.writer,
        deleter: device.deleter,
      );

      await storage.load();
      expect(storage.registerKey('C0C1C2C3C4C5'), isTrue);
      await storage.upload();

      expect(
        device.files[mfClassicKeyDict.backup],
        'A0A1A2A3A4A5\nB0B1B2B3B4B5\nMY SPARE KEY\n',
        reason: 'it still holds the keys the truncated dictionary lost',
      );
      expect(device.writes, [
        mfClassicKeyDict.user,
      ], reason: 'the copy is not rewritten from what was just read');
      expect(
        device.deletes,
        isEmpty,
        reason: 'a copy nothing could read is not one this write carried',
      );
    });
  });

  group('a copy that could not be written', () {
    test('reports failed, not kept', () async {
      // The dictionary is overwritten with nothing behind it. Reporting `kept`
      // here puts "none of them are lost" on screen over a file that does not
      // exist.
      final device = _device({mfClassicKeyDict.user: 'A0A1A2A3A4A5\n'});
      final storage = KeyDictStorage.withSeams(
        paths: mfClassicKeyDict,
        reader: device.reader,
        writer: (path, data) async {
          if (path == mfClassicKeyDict.backup) {
            throw Exception('the card will not take the copy');
          }
          return device.writer(path, data);
        },
        deleter: device.deleter,
      );

      await storage.load();
      expect(storage.registerKey('C0C1C2C3C4C5'), isTrue);
      await storage.upload();

      expect(storage.backup, KeyDictBackup.failed);
      expect(device.files.containsKey(mfClassicKeyDict.backup), isFalse);
    });
  });
}

/// The width rule, which is new on this branch and decides what is a key of
/// this dictionary. It used not to be applied at all, so a 12-character MIFARE
/// key in the 32-character Ultralight-C file was deduplicated against and
/// counted as a key that card might accept.
///
/// The rule it must not become: deleting the line. A wrong-width line is either
/// another protocol's key in the wrong file or an edit that lost a character,
/// and the second is a typo the user has to be able to see to fix.
void _widthGroup() {
  group('the width of a key in this dictionary', () {
    test('a line of the wrong width survives the round trip', () async {
      final device = _device({
        mfUltralightCKeyDict.user:
            '${'A' * 32}\n'
            'B0B1B2B3B4B5\n'
            '${'C' * 32}\n',
      });
      final storage = KeyDictStorage.withSeams(
        paths: mfUltralightCKeyDict,
        reader: device.reader,
        writer: device.writer,
        deleter: device.deleter,
      );

      await storage.load();
      expect(storage.registerKey('D' * 32), isTrue);
      await storage.upload();

      final written = device.files[mfUltralightCKeyDict.user]!.trim().split(
        '\n',
      );
      expect(
        written,
        ['A' * 32, 'B0B1B2B3B4B5', 'C' * 32, 'D' * 32],
        reason:
            'the write-back replaces the file with the file plus what is new. '
            'Returning only the lines this class recognised deleted the rest '
            'from the card, and from the copy beside it, with one caught line '
            'as the only record.',
      );
    });

    test('and is reported by its width, never by what it says', () async {
      // Sent with every other kept line, and the user is told that keys are
      // not: eleven of a key's twelve characters are the key.
      recordKeptLines();
      const short = 'A0A1A2A3A4A';
      final device = _device({
        mfClassicKeyDict.user:
            'FFFFFFFFFFFF\n$short\n${'B' * 32}\n${'C\n' * 4}',
      });
      final storage = KeyDictStorage.withSeams(
        paths: mfClassicKeyDict,
        reader: device.reader,
        writer: device.writer,
        deleter: device.deleter,
      );

      await storage.load();

      // As it is sent: the scrubber takes a dictionary's file name, and the
      // line has to say which dictionary it was all the same.
      final line = Scrub.outbound(
        keptLines.singleWhere((l) => l.contains('not treated')),
      );
      expect(line, contains('mf_classic_dict_user: 6 line(s)'));
      expect(line, endsWith('the first of length 11, 32, 1, 1, 1'));
      expect(line, isNot(contains(short)));
      expect(line, isNot(contains('BBBB')));
    });

    test('and is in the copy, which is what the copy is for', () async {
      final device = _device({
        mfUltralightCKeyDict.user: '${'A' * 32}\nB0B1B2B3B4B5\n',
      });
      final storage = KeyDictStorage.withSeams(
        paths: mfUltralightCKeyDict,
        reader: device.reader,
        // Fails the dictionary write, which is when the copy matters: the
        // firmware has already truncated the file by then.
        writer: (path, data) async {
          if (path == mfUltralightCKeyDict.user) {
            device.files.remove(path);
            throw Exception('write died mid-file');
          }
          return device.writer(path, data);
        },
        deleter: device.deleter,
      );

      await storage.load();
      storage.registerKey('D' * 32);
      await expectLater(storage.upload(), throwsA(isA<Exception>()));

      expect(storage.backup, KeyDictBackup.kept);
      expect(device.files[mfUltralightCKeyDict.backup]!.trim().split('\n'), [
        'A' * 32,
        'B0B1B2B3B4B5',
      ]);
    });

    test('a key of the wrong width is refused, not written', () async {
      final device = _device({mfUltralightCKeyDict.user: '${'A' * 32}\n'});
      final storage = KeyDictStorage.withSeams(
        paths: mfUltralightCKeyDict,
        reader: device.reader,
        writer: device.writer,
        deleter: device.deleter,
      );

      await storage.load();

      expect(
        storage.registerKey('B0B1B2B3B4B5'),
        isFalse,
        reason:
            'the same rule the loader applies, applied on the way out: without '
            'it the key is written, reported as added, and then skipped by the '
            'next load - so it is never deduplicated against again',
      );
      expect(await storage.upload(), isEmpty);
      expect(device.writes, isEmpty);
    });

    test('and a key of the right width still goes in', () async {
      final device = _device({mfUltralightCKeyDict.user: '${'A' * 32}\n'});
      final storage = KeyDictStorage.withSeams(
        paths: mfUltralightCKeyDict,
        reader: device.reader,
        writer: device.writer,
        deleter: device.deleter,
      );

      await storage.load();
      expect(storage.registerKey('B' * 32), isTrue);
      expect(await storage.upload(), ['B' * 32]);
    });
  });
}

/// The copy a failed write leaves behind, on the next attempt.
///
/// The sequence this is about destroyed a dictionary across two attempts and
/// reported success: attempt one copies N keys and then truncates the file to
/// M, attempt two reads the truncated file, overwrites the copy with it, writes
/// it back, and deletes the copy.
void _repairGroup() {
  group('a copy left behind by a failed write', () {
    test('is folded back in rather than overwritten', () async {
      final device = _device({
        // What attempt one truncated the dictionary to, and the copy it made
        // first.
        mfClassicKeyDict.user: 'A0A1A2A3A4A5\n',
        mfClassicKeyDict.backup: 'A0A1A2A3A4A5\nB0B1B2B3B4B5\nMY SPARE KEY\n',
      });
      final storage = KeyDictStorage.withSeams(
        paths: mfClassicKeyDict,
        reader: device.reader,
        writer: device.writer,
        deleter: device.deleter,
      );

      await storage.load();
      expect(storage.registerKey('C0C1C2C3C4C5'), isTrue);
      await storage.upload();

      expect(
        device.files[mfClassicKeyDict.user]!.trim().split('\n'),
        ['B0B1B2B3B4B5', 'MY SPARE KEY', 'A0A1A2A3A4A5', 'C0C1C2C3C4C5'],
        reason:
            'the keys the failed write dropped are back, and the new one is '
            'appended. The copy is by construction an earlier copy of this '
            'same file, so every line in it either is already here or belongs '
            'here.',
      );
      expect(
        device.writes,
        [mfClassicKeyDict.user],
        reason:
            'and the copy is not overwritten with the truncated file it is '
            'standing in for',
      );
      expect(
        device.files.containsKey(mfClassicKeyDict.backup),
        isFalse,
        reason: 'cleared only once the write that carried its lines landed',
      );
    });

    test('is not deleted when the write fails again', () async {
      final device = _device({
        mfClassicKeyDict.user: 'A0A1A2A3A4A5\n',
        mfClassicKeyDict.backup: 'A0A1A2A3A4A5\nB0B1B2B3B4B5\n',
      });
      final storage = KeyDictStorage.withSeams(
        paths: mfClassicKeyDict,
        reader: device.reader,
        writer: (path, data) async =>
            throw Exception('the card is still unhappy'),
        deleter: device.deleter,
      );

      await storage.load();
      storage.registerKey('C0C1C2C3C4C5');
      await expectLater(storage.upload(), throwsA(isA<Exception>()));

      expect(device.files[mfClassicKeyDict.backup]!.trim().split('\n'), [
        'A0A1A2A3A4A5',
        'B0B1B2B3B4B5',
      ], reason: 'still the only copy of the keys the first attempt dropped');
      expect(storage.backup, KeyDictBackup.kept);
    });

    test('a run that finds nothing new still repairs the dictionary', () async {
      final device = _device({
        mfClassicKeyDict.user: 'A0A1A2A3A4A5\n',
        mfClassicKeyDict.backup: 'A0A1A2A3A4A5\nB0B1B2B3B4B5\n',
      });
      final storage = KeyDictStorage.withSeams(
        paths: mfClassicKeyDict,
        reader: device.reader,
        writer: device.writer,
        deleter: device.deleter,
      );

      await storage.load();
      // Nothing to add: the key was already there. The empty-delta skip would
      // otherwise return before the repair, leaving the truncation in place
      // and the copy sitting beside it forever.
      expect(storage.registerKey('A0A1A2A3A4A5'), isFalse);

      expect(await storage.upload(), isEmpty);
      expect(device.files[mfClassicKeyDict.user]!.trim().split('\n'), [
        'B0B1B2B3B4B5',
        'A0A1A2A3A4A5',
      ]);
    });
  });
}
