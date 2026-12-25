import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/incoming_file/service.dart';

import 'incoming_fakes.dart';
import 'kept_lines.dart';

/// What the app makes of each answer the Android side gives.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(recordKeptLines);

  test('a file that was copied is handed out once', () async {
    final phone = FakePhone()
      ..waiting.add({'name': 'Gate.sub', 'path': '/cache/1/content'});
    final files = IncomingFiles();

    final file = await files.take();
    expect(file, isA<ReadableFile>());
    file as ReadableFile;
    expect(file.name, 'Gate.sub');
    expect(file.copy.path, File('/cache/1/content').path);
    expect(await files.take(), isNull);
    expect(phone.waiting, isEmpty);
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
    await phone.send({'name': 'a.sub', 'path': '/cache/1/content'});
    await phone.send({'name': 'b.sub', 'path': '/cache/2/content'});
    expect(heard, 2);
  });

  test('a word it does not know is refused, not ignored', () async {
    IncomingFiles();
    await expectLater(
      FakePhone().call('nonsense'),
      throwsA(isA<MissingPluginException>()),
    );
  });
}
