import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/path.dart';
import 'package:qunleashed/services/incoming_file/service.dart';

import 'incoming_fakes.dart';
import 'kept_lines.dart';

/// What the app makes of each answer the Android side gives.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(recordKeptLines);

  test('a file that was copied is handed out', () async {
    final phone = FakePhone()
      ..waiting.add({'name': 'Gate.sub', 'copy': '/cache/1/content'});
    final files = IncomingFiles();

    final file = await files.take();
    expect(file, isA<CopiedFile>());
    file as CopiedFile;
    expect(file.name, 'Gate.sub');
    expect(file.path, '/cache/1/content');
    expect(await files.take(), isNull);
    expect(phone.waiting, isEmpty);
  });

  // What `incoming_file.cc` says on Linux.
  test('a file that stays where it is is handed out as the original', () async {
    FakePhone().waiting.add({'path': '/home/me/Gate.sub'});
    final file = await IncomingFiles().take();
    expect(file, isA<OriginalFile>());
    expect(file!.name, 'Gate.sub');
    expect((file as OriginalFile).path, '/home/me/Gate.sub');
  });

  test('one that is too large says how much is taken', () async {
    FakePhone().waiting.add({
      'name': 'big.sub',
      'error': 'tooLarge',
      'maxBytes': 32,
    });
    final file = await IncomingFiles().take();
    expect(file, isA<UnreadableFile>());
    expect((file as UnreadableFile).maxBytes, 32);
    expect(keptLines, isEmpty, reason: 'nothing of ours failed');
  });

  test(
    'one that could not be read is kept in the log without its name',
    () async {
      FakePhone().waiting.add({
        'name': 'My garage.sub',
        'error': 'unreadable',
        'cause': 'SecurityException',
      });
      final file = await IncomingFiles().take();
      expect(file, isA<UnreadableFile>());
      expect((file as UnreadableFile).maxBytes, isNull);
      expect(file.name, 'My garage.sub');
      expect(keptLines.single, contains('SecurityException'));
      expect(keptLines.single, isNot(contains('garage')));
    },
  );

  test('its listeners hear about each arrival', () async {
    final phone = FakePhone();
    final files = IncomingFiles();
    var heard = 0;
    files.addListener(() => heard++);
    await phone.send({'name': 'a.sub', 'copy': '/cache/1/content'});
    await phone.send({'name': 'b.sub', 'copy': '/cache/2/content'});
    expect(heard, 2);
  });

  group('once nothing needs it', () {
    late Directory folder;
    late File file;
    setUp(() {
      folder = Directory.systemTemp.createTempSync('qunleashed_incoming');
      file = File(pathJoin([folder.path, 'content']))..createSync();
    });
    tearDown(() {
      if (folder.existsSync()) folder.deleteSync(recursive: true);
    });

    test('a copy is deleted, and the folder it was alone in', () async {
      await CopiedFile(name: 'Gate.sub', path: file.path).release();
      expect(folder.existsSync(), isFalse);
      expect(keptLines, isEmpty);
    });

    test('a folder that holds more is left', () async {
      final other = File(pathJoin([folder.path, 'thesis.txt']))..createSync();
      await CopiedFile(name: 'Gate.sub', path: file.path).release();
      expect(other.existsSync(), isTrue);
    });

    test('an original stays', () async {
      await OriginalFile(file.path).release();
      expect(file.existsSync(), isTrue);
    });
  });

  test('an original is called what its path ends with', () {
    final folder = Directory.current.path;
    expect(OriginalFile('$folder/Gate.sub').name, 'Gate.sub');
    // As Windows writes it.
    expect(OriginalFile('$folder\\Gate.sub').name, 'Gate.sub');
  });

  test('a word it does not know is refused, not ignored', () async {
    IncomingFiles();
    await expectLater(
      FakePhone().call('nonsense'),
      throwsA(isA<MissingPluginException>()),
    );
  });
}
