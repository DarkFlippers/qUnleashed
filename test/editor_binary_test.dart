import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/archive/editor/hex/binary.dart';

/// What the text editor may open. Any byte that is not UTF-8 would be replaced
/// on Save.
void main() {
  Uint8List bytes(List<List<int>> parts) =>
      Uint8List.fromList([for (final part in parts) ...part]);
  final line = ascii.encode('REM a line that is plain text\n');
  final long = bytes([for (var i = 0; i < 1000; i++) line]);

  test('text is not binary, however long it is', () {
    expect(textIn(const []), isNotNull);
    expect(textIn(line), isNotNull);
    expect(textIn(long), isNotNull);
  });

  test('a character that is not UTF-8 is found at the very end too', () {
    // `Г` as Windows-1251 writes it.
    expect(
      textIn(
        bytes([
          line,
          [0xc3, 0x0a],
        ]),
      ),
      isNull,
    );
    expect(
      textIn(
        bytes([
          long,
          [0xc3, 0x0a],
        ]),
      ),
      isNull,
    );
  });

  test('a UTF-8 character is text wherever it is, also across byte 8192', () {
    for (var before = 8180; before < 8200; before++) {
      expect(
        textIn(bytes([List.filled(before, 0x61), utf8.encode('Г€'), long])),
        isNotNull,
        reason: 'after $before bytes',
      );
    }
  });

  test('a zero byte, many control characters and UTF-16 are binary', () {
    // One zero byte is within what control characters may be, so this is about
    // the zero byte alone.
    expect(
      textIn(
        bytes([
          line,
          line,
          [0],
        ]),
      ),
      isNull,
    );
    expect(textIn(List.filled(100, 0x01)), isNull);
    expect(textIn([0xff, 0xfe, 0x41, 0x00]), isNull);
  });
}
