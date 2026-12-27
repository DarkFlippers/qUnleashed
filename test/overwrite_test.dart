import 'dart:convert';
import 'dart:io' as io;

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/storage/overwrite.dart';

import 'documents_root_fakes.dart';
import 'failing_file.dart';
import 'kept_lines.dart';

/// Saving over a file the user may have no other copy of.
void main() {
  setUp(recordKeptLines);

  late io.File file;
  setUp(() => file = io.File('${useTempRoot().path}/Gate.sub'));

  for (final (held, saved) in [
    ('old', 'a longer text'),
    ('an old text', 'new'),
    ('old', 'new'),
    ('', 'new'),
    ('old', ''),
    (null, 'new'),
  ]) {
    test('${jsonEncode(held)} becomes ${jsonEncode(saved)}', () {
      if (held != null) file.writeAsStringSync(held);
      overwriteSync(file, utf8.encode(saved));
      expect(file.readAsStringSync(), saved);
    });
  }

  for (final (why, save, failing) in <(String, String, FailingFile Function())>[
    (
      'No space left on device',
      'a text that is longer',
      () => FailingFile(file, room: 15),
    ),
    ('locked', 'a text that is longer', () => FailingFile(file, locked: 0)),
    // Locked where the save does not write: that must not be written back.
    ('mapped', 'new', () => FailingFile(file, mapped: true, locked: 9)),
  ]) {
    test('it holds what it held when the system says "$why"', () {
      file.writeAsStringSync('an old text');
      expect(
        () => overwriteSync(failing(), utf8.encode(save)),
        throwsA(
          isA<io.FileSystemException>().having(
            (e) => e.osError?.message,
            'reason',
            why,
          ),
        ),
      );
      expect(file.readAsStringSync(), 'an old text');
    });
  }

  test(
    'when the old contents are refused, the log says so without the name',
    () {
      file.writeAsStringSync('an old text');
      expect(
        () => overwriteSync(
          FailingFile(file, locked: 0),
          utf8.encode('a text that is longer'),
        ),
        throwsA(isA<io.FileSystemException>()),
      );
      expect(keptLines.single, endsWith('was refused: FileSystemException'));
      expect(keptLines.single, isNot(contains('Gate')));
    },
  );
}
