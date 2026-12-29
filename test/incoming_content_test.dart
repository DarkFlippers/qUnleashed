import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/archive/category.dart';
import 'package:qunleashed/components/codec/fap/info.dart';
import 'package:qunleashed/services/incoming_file/content.dart';

import 'fap_fixture.dart';

/// What a file from another app is taken for, by its name and by its first
/// line, and the name it gets.
void main() {
  Uint8List text(String body) => Uint8List.fromList(utf8.encode(body));
  final sub = text('Filetype: Flipper SubGhz Key File\nVersion: 1\n');

  (String, ArchiveCategory)? editable(String? name, Uint8List bytes) =>
      switch (identifyIncoming(name, bytes)) {
        ArchiveFile(:final name, :final category) => (name, category),
        _ => null,
      };

  group('by extension', () {
    for (final (name, category) in const [
      ('a.sub', ArchiveCategory.subghz),
      ('a.nfc', ArchiveCategory.nfc),
      ('a.rfid', ArchiveCategory.rfid),
      ('a.t5577', ArchiveCategory.rfid),
      ('a.ibtn', ArchiveCategory.ibutton),
      ('a.ir', ArchiveCategory.infrared),
      ('a.txt', ArchiveCategory.badusb),
      ('a.js', ArchiveCategory.javascript),
      ('A.SUB', ArchiveCategory.subghz),
    ]) {
      test(name, () {
        expect(editable(name, text('whatever is in it')), (name, category));
      });
    }

    test('a .fap has nothing to edit', () {
      final found = identifyIncoming('snake.fap', buildFap());
      expect(found, isA<AppFile>().having((f) => f.name, 'name', 'snake.fap'));
    });

    test('the contents do not overrule it', () {
      expect(editable('a.nfc', sub), ('a.nfc', ArchiveCategory.nfc));
    });
  });

  group('by the first line, when the name says nothing', () {
    for (final (type, extension) in const [
      ('Flipper SubGhz Key File', 'sub'),
      ('Flipper SubGhz RAW File', 'sub'),
      ('Flipper NFC device', 'nfc'),
      ('Flipper RFID key', 'rfid'),
      ('Flipper T5577 dump', 't5577'),
      ('Flipper iButton key', 'ibtn'),
      ('IR signals file', 'ir'),
      ('IR library file', 'ir'),
    ]) {
      test(type, () {
        final bytes = text('Filetype: $type\r\nVersion: 1\r\n');
        expect(editable('document', bytes)?.$1, 'document.$extension');
      });
    }

    test('a name that lost its extension gets it back', () {
      expect(
        editable('DOC-20261225-WA0001.', sub)?.$1,
        'DOC-20261225-WA0001.sub',
      );
      // Only the dot at the end: the other one is in the name.
      expect(editable('Gate 433.92.', sub)?.$1, 'Gate 433.92.sub');
      expect(editable('Gate.sub.txt', sub)?.$1, 'Gate.sub');
      expect(editable('Gate.txt', sub)?.$1, 'Gate.sub');
      expect(editable('Gate.bin', sub)?.$1, 'Gate.sub');
      expect(editable(null, sub)?.$1, 'file.sub');
    });

    test('an app is known by what is in it', () {
      final found = identifyIncoming('1000012', buildFap());
      expect(
        found,
        isA<AppFile>().having((f) => f.name, 'name', '1000012.fap'),
      );
    });

    test('what is no Flipper file is nothing', () {
      expect(identifyIncoming('a.pdf', text('%PDF-1.4')), isNull);
      expect(identifyIncoming('a', text('')), isNull);
      expect(identifyIncoming('nfc', text('')), isNull);
      expect(identifyIncoming('a', text('Filetype: Something else')), isNull);
    });

    test('nor is a program that is no app', () {
      final program = buildFap();
      final name = '.fapmeta'.codeUnits;
      for (var i = 0; i < program.length - name.length; i++) {
        if (listEquals(program.sublist(i, i + name.length), name)) {
          program[i + 1] = 'x'.codeUnitAt(0);
        }
      }
      expect(FapInfo.parse(program), isNotNull, reason: 'still a program');
      expect(FapInfo.parse(program)!.manifest, isNull);
      expect(identifyIncoming('a', program), isNull);
    });
  });

  // The other app chose it, and it is asked for on the Flipper and the phone.
  group('the name is one safe segment', () {
    String named(String raw) => editable(raw, sub)!.$1;

    test('no path', () {
      expect(named('../../databases/a.sub'), 'a.sub');
      expect(named(r'..\..\a.sub'), 'a.sub');
      expect(named('/data/a.sub'), 'a.sub');
    });

    test('no hidden name, and none that is all dots', () {
      expect(named('.a.sub'), 'a.sub');
      expect(named('..'), 'file.sub');
      expect(named('.sub'), 'sub.sub');
    });

    test('no space around it', () {
      expect(editable(' a.js ', text('whatever is in it'))?.$1, 'a.js');
    });

    test('nothing a file system refuses', () {
      expect(named('a\u0000b:c?.sub'), 'a_b_c_.sub');
      expect(
        identifyIncoming('a:b?.fap', buildFap()),
        isA<AppFile>().having((f) => f.name, 'name', 'a_b_.fap'),
      );
    });

    test('and otherwise what it was', () {
      expect(
        named('\u0413\u0430\u0440\u0430\u0436 (1).sub'),
        '\u0413\u0430\u0440\u0430\u0436 (1).sub',
      );
    });
  });

  test('the list a user is told is what is opened, each once', () {
    expect(incomingExtensions.toSet().length, incomingExtensions.length);
    for (final extension in incomingExtensions) {
      expect(identifyIncoming('a$extension', text('x')), isNotNull);
    }
    expect(incomingExtensions, contains('.fap'));
    expect(incomingExtensions, contains('.t5577'));
  });
}
