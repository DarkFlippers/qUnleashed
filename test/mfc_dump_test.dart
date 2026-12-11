// The MIFARE Classic dump the reader-key wizard emulates.
//
// What makes it worth testing rather than reading: the firmware loads exactly
// what this writes, and a mistake does not fail loudly. A wrong block 0 or
// ATQA emulates a card the reader does not recognise; a key patched into the
// wrong trailer bytes emulates the old key and reads as "the recovered key
// does not open the door"; a `??` turned into 00 silently rewrites a block the
// reader wrote.
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/mifare/mfc_dump.dart';

const _trailer = 'FF FF FF FF FF FF FF 07 80 69 FF FF FF FF FF FF';
const _zeros = '00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00';

/// What the firmware writes for a card it read in part: block 2 never read,
/// sector 0's key B never found. Shaped like `mf_classic_save`'s output,
/// comments included.
String _firmwareFile({
  int version = 4,
  String atqa = '00 04',
  String type = '1K',
  int blocks = 64,
}) {
  final lines = [
    'Filetype: Flipper NFC device',
    'Version: $version',
    '# Device type can be ISO14443-3A, Mifare Classic, ...',
    'Device type: Mifare Classic',
    '# UID is common for all formats',
    'UID: DE AD BE EF',
    '# ISO14443-3A specific data',
    'ATQA: $atqa',
    'SAK: 08',
    '# Mifare Classic specific data',
    'Mifare Classic type: $type',
    'Data format version: 2',
    "# Mifare Classic blocks, '??' means unknown data",
    'Block 0: DE AD BE EF 22 08 04 00 62 63 64 65 66 67 68 69',
    'Block 1: 00 00 00 00 00 00 00 12 34 56 78 00 00 00 00 00',
    'Block 2: ?? ?? ?? ?? ?? ?? ?? ?? ?? ?? ?? ?? ?? ?? ?? ??',
    'Block 3: A0 A1 A2 A3 A4 A5 FF 07 80 69 ?? ?? ?? ?? ?? ??',
    for (var i = 4; i < blocks; i++)
      'Block $i: ${i % 4 == 3 ? _trailer : _zeros}',
  ];
  return '${lines.join('\n')}\n';
}

/// The value of [key] in [text], as the firmware's loader would find it.
String? _value(String text, String key) {
  for (final line in text.split('\n')) {
    if (line.startsWith('$key: ')) return line.substring(key.length + 2);
  }
  return null;
}

String _replacing(String text, String key, String value) => text
    .split('\n')
    .map((l) => l.startsWith('$key: ') ? '$key: $value' : l)
    .join('\n');

String _without(String text, String key) =>
    text.split('\n').where((l) => !l.startsWith('$key: ')).join('\n');

void main() {
  group('a blank card', () {
    test(
      '4-byte UID: block 0 as the firmware generates it, UID in block 1',
      () {
        final text = MfcDump.blank(uid: const [0x04, 0xA1, 0xB2, 0xC3])
            .render();

        expect(_value(text, 'UID'), '04 A1 B2 C3');
        expect(_value(text, 'ATQA'), '00 04');
        expect(_value(text, 'SAK'), '08');
        expect(_value(text, 'Mifare Classic type'), '1K');
        // BCC 04^A1^B2^C3 = D4, then SAK and ATQA low byte first
        expect(
          _value(text, 'Block 0'),
          '04 A1 B2 C3 D4 08 04 00 FF FF FF FF FF FF FF FF',
        );
        expect(
          _value(text, 'Block 1'),
          '04 A1 B2 C3 00 00 00 00 00 00 00 00 00 00 00 00',
        );
        expect(
          _value(text, 'Block 2'),
          '00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00',
        );
        for (final trailer in ['Block 3', 'Block 59', 'Block 63']) {
          expect(
            _value(text, trailer),
            'FF FF FF FF FF FF FF 07 80 69 FF FF FF FF FF FF',
            reason: trailer,
          );
        }
        expect(_value(text, 'Block 64'), isNull);
      },
    );

    test('7-byte UID: no BCC, and ATQA says double size', () {
      const uid = [0x04, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66];
      final text = MfcDump.blank(uid: uid).render();

      expect(_value(text, 'ATQA'), '00 44');
      expect(
        _value(text, 'Block 0'),
        '04 11 22 33 44 55 66 08 44 00 FF FF FF FF FF FF',
      );
      expect(
        _value(text, 'Block 1'),
        '04 11 22 33 44 55 66 00 00 00 00 00 00 00 00 00',
      );
    });

    test('4K: its SAK and ATQA, and the 16-block sectors past 31', () {
      final dump = MfcDump.blank(
        uid: const [0x01, 0x02, 0x03, 0x04],
        type: MfcType.classic4k,
      );
      final text = dump.render();

      expect(_value(text, 'SAK'), '18');
      expect(_value(text, 'ATQA'), '00 02');
      expect(_value(text, 'Mifare Classic type'), '4K');
      expect(dump.blocks, hasLength(256));
      const trailer = _trailer;
      expect(_value(text, 'Block 127'), trailer);
      expect(_value(text, 'Block 131'), isNot(trailer));
      expect(_value(text, 'Block 143'), trailer);
      expect(_value(text, 'Block 255'), trailer);
    });

    test('Mini: its name, SAK and ATQA, and 5 sectors', () {
      final dump = MfcDump.blank(uid: const [1, 2, 3, 4], type: MfcType.mini);
      final text = dump.render();

      expect(_value(text, 'Mifare Classic type'), 'MINI');
      expect(_value(text, 'SAK'), '09');
      expect(_value(text, 'ATQA'), '00 08');
      expect(dump.blocks, hasLength(20));
    });

    test('4K with a 7-byte UID: ATQA says both', () {
      final text = MfcDump.blank(
        uid: const [4, 1, 2, 3, 4, 5, 6],
        type: MfcType.classic4k,
      ).render();

      expect(_value(text, 'ATQA'), '00 42');
    });

    test('every key reads as the factory default', () {
      final dump = MfcDump.blank(uid: const [1, 2, 3, 4]);
      for (var sector = 0; sector < 16; sector++) {
        expect(dump.keyOf(sector, MfcKeyType.a), 'FFFFFFFFFFFF');
        expect(dump.keyOf(sector, MfcKeyType.b), 'FFFFFFFFFFFF');
      }
    });

    test('refuses what the firmware cannot emulate as asked', () {
      expect(() => MfcDump.blank(uid: List.filled(10, 1)), throwsArgumentError);
      expect(() => MfcDump.blank(uid: const [1, 2, 3]), throwsArgumentError);
      expect(
        () => MfcDump.blank(uid: const [1, 2, 3, 256]),
        throwsArgumentError,
      );
      expect(
        () => MfcDump.blank(uid: const [1, 2, 3, 4], type: MfcType.classic2k),
        throwsArgumentError,
      );
    });
  });

  group('the file', () {
    test('fields in the order the firmware loader scans for them', () {
      final text = MfcDump.blank(uid: const [1, 2, 3, 4]).render();
      final order = [
        'Filetype: Flipper NFC device',
        'Version: 4',
        'Device type: Mifare Classic',
        'UID: ',
        'ATQA: ',
        'SAK: ',
        'Mifare Classic type: ',
        'Data format version: 2',
        'Block 0: ',
        'Block 63: ',
      ].map(text.indexOf).toList();

      expect(order, everyElement(isNonNegative));
      expect(order, orderedEquals([...order]..sort()));
    });

    test('reads back exactly what it wrote', () {
      final dump = MfcDump.blank(
        uid: const [0x04, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66],
        type: MfcType.classic4k,
      ).withKey(14, MfcKeyType.b, 'a0a1a2a3a4a5');

      expect(MfcDump.parse(dump.render()).render(), dump.render());
    });

    test('a file the firmware wrote round-trips, unknown bytes included', () {
      final text = _firmwareFile();
      final dump = MfcDump.parse(text);

      expect(dump.uid, [0xDE, 0xAD, 0xBE, 0xEF]);
      expect(dump.blocks[2], everyElement(isNull));
      expect(dump.keyOf(0, MfcKeyType.a), 'A0A1A2A3A4A5');
      expect(dump.keyOf(0, MfcKeyType.b), isNull);
      // Comments aside, the same lines the firmware wrote.
      final fields = text.split('\n').where((l) => !l.startsWith('#'));
      expect(dump.render().split('\n'), containsAllInOrder(fields));
    });

    test('a 2K reads as 32 sectors of 4 blocks', () {
      final text = _firmwareFile(type: '2K', blocks: 128);
      final dump = MfcDump.parse(text);

      expect(dump.blocks, hasLength(128));
      expect(dump.keyOf(31, MfcKeyType.a), 'FFFFFFFFFFFF');
    });

    test('of a key given twice, the first counts, as in the firmware', () {
      final text = _firmwareFile().replaceFirst(
        'Block 5:',
        'Block 4: 44 44 44 44 44 44 44 44 44 44 44 44 44 44 44 44\nBlock 5:',
      );

      expect(MfcDump.parse(text).blocks[4], List.filled(16, 0));
    });

    test('version 3 already wrote ATQA high byte first', () {
      final dump = MfcDump.parse(_firmwareFile(version: 3, atqa: '00 04'));

      expect(dump.atqa, [0x00, 0x04]);
    });

    test('version 2 kept ATQA low byte first; it is written high first', () {
      final dump = MfcDump.parse(_firmwareFile(version: 2, atqa: '04 00'));

      expect(dump.atqa, [0x00, 0x04]);
      expect(_value(dump.render(), 'ATQA'), '00 04');
      expect(_value(dump.render(), 'Version'), '4');
    });
  });

  group('patching a key', () {
    test('writes key A or key B and nothing else', () {
      final before = MfcDump.blank(uid: const [1, 2, 3, 4]);
      final after = before
          .withKey(14, MfcKeyType.a, 'A0A1A2A3A4A5')
          .withKey(14, MfcKeyType.b, 'B0B1B2B3B4B5');

      expect(after.blocks[59], [
        0xA0, 0xA1, 0xA2, 0xA3, 0xA4, 0xA5, //
        0xFF, 0x07, 0x80, 0x69, //
        0xB0, 0xB1, 0xB2, 0xB3, 0xB4, 0xB5, //
      ]);
      for (var i = 0; i < 64; i++) {
        if (i != 59) expect(after.blocks[i], before.blocks[i], reason: '$i');
      }
      expect(after.keyOf(14, MfcKeyType.a), 'A0A1A2A3A4A5');
      expect(before.keyOf(14, MfcKeyType.a), 'FFFFFFFFFFFF', reason: 'a copy');
    });

    test('fills in a key the firmware never found, and keeps other ??', () {
      final after = MfcDump.parse(_firmwareFile())
          .withKey(0, MfcKeyType.b, 'B0B1B2B3B4B5');

      expect(after.keyOf(0, MfcKeyType.b), 'B0B1B2B3B4B5');
      expect(after.blocks[2], everyElement(isNull));
      expect(
        _value(after.render(), 'Block 2'),
        '?? ?? ?? ?? ?? ?? ?? ?? ?? ?? ?? ?? ?? ?? ?? ??',
      );
    });

    test('changes one line of the file, on a 4K too', () {
      final before = MfcDump.blank(
        uid: const [4, 1, 2, 3, 4, 5, 6],
        type: MfcType.classic4k,
      );
      final after = before.withKey(14, MfcKeyType.b, 'B0B1B2B3B4B5');
      final a = before.render().split('\n');
      final b = after.render().split('\n');

      expect(b, hasLength(a.length));
      final changed = [
        for (var i = 0; i < a.length; i++)
          if (a[i] != b[i]) b[i],
      ];
      expect(changed, [
        'Block 59: FF FF FF FF FF FF FF 07 80 69 B0 B1 B2 B3 B4 B5',
      ]);
    });

    test('into a trailer the firmware read none of, only the key', () {
      final text = _firmwareFile().replaceFirst(
        'Block 7: FF FF FF FF FF FF FF 07 80 69 FF FF FF FF FF FF',
        'Block 7: ?? ?? ?? ?? ?? ?? ?? ?? ?? ?? ?? ?? ?? ?? ?? ??',
      );
      final after = MfcDump.parse(text)
          .withKey(1, MfcKeyType.a, 'A0A1A2A3A4A5');

      expect(
        _value(after.render(), 'Block 7'),
        'A0 A1 A2 A3 A4 A5 ?? ?? ?? ?? ?? ?? ?? ?? ?? ??',
      );
    });

    test('a 4K sector past 31 keeps its trailer at the 16th block', () {
      final dump = MfcDump.blank(
        uid: const [1, 2, 3, 4],
        type: MfcType.classic4k,
      ).withKey(39, MfcKeyType.a, '010203040506');

      expect(dump.blocks[255].sublist(0, 6), [1, 2, 3, 4, 5, 6]);
    });

    test(
      'refuses a key that is not 12 hex digits or a sector off the card',
      () {
        final dump = MfcDump.blank(uid: const [1, 2, 3, 4]);

        expect(
          () => dump.withKey(0, MfcKeyType.a, 'A0A1A2A3A4'),
          throwsArgumentError,
        );
        expect(
          () => dump.withKey(0, MfcKeyType.a, 'G0A1A2A3A4A5'),
          throwsArgumentError,
        );
        // The sector check's own error: indexing past the blocks throws one
        // too, which would pass a bare throwsRangeError without it.
        final offTheCard = throwsA(
          isA<RangeError>().having((e) => e.name, 'name', 'sector'),
        );
        expect(
          () => dump.withKey(16, MfcKeyType.a, 'A0A1A2A3A4A5'),
          offTheCard,
        );
        expect(() => dump.keyOf(-1, MfcKeyType.a), offTheCard);
      },
    );
  });

  group('refusing a file', () {
    final good = _firmwareFile();
    final cases = {
      'another file type': _replacing(good, 'Filetype', 'Flipper RFID key'),
      'another card': _replacing(good, 'Device type', 'NTAG/Ultralight'),
      'an unknown size': _replacing(good, 'Mifare Classic type', '8K'),
      'no UID': _without(good, 'UID'),
      'a 10-byte UID': _replacing(good, 'UID', List.filled(10, '01').join(' ')),
      'no SAK': _without(good, 'SAK'),
      'a short ATQA': _replacing(good, 'ATQA', '04'),
      'a missing block': _without(good, 'Block 63'),
      'a short block': _replacing(good, 'Block 5', '00 00'),
      'a long block': _replacing(good, 'Block 5', '${'00 ' * 16}00'),
      'an unknown UID byte': _replacing(good, 'UID', 'DE AD ?? EF'),
      'a version the firmware no longer loads': _replacing(
        good,
        'Version',
        '1',
      ),
      'no data format version': _without(good, 'Data format version'),
      'data format 1, whose bytes load as unread': _replacing(
        good,
        'Data format version',
        '1',
      ),
      'a signed byte': _replacing(good, 'Block 5', '-1 ${'00 ' * 15}'.trim()),
      'a non-hex byte': _replacing(good, 'Block 5', 'G0 ${'00 ' * 15}'.trim()),
    };
    for (final MapEntry(key: what, value: text) in cases.entries) {
      test(what, () {
        expect(() => MfcDump.parse(text), throwsFormatException);
      });
    }
  });

  group('the card a file holds', () {
    test('is its UID, ATQA, SAK and type', () {
      final identity = MfcIdentity.parse(_firmwareFile());

      expect(identity.uid, [0xDE, 0xAD, 0xBE, 0xEF]);
      expect(identity.atqa, [0x00, 0x04]);
      expect(identity.sak, 0x08);
      expect(identity.type, MfcType.classic1k);
    });

    test('takes ATQA low byte first from a version-2 file', () {
      final identity = MfcIdentity.parse(
        _firmwareFile(version: 2, atqa: '04 00'),
      );

      expect(identity.atqa, [0x00, 0x04]);
    });

    test('reads no block, nor the data format', () {
      final good = _firmwareFile();
      for (final text in [
        _without(good, 'Block 63'),
        _replacing(good, 'Block 5', '00 00'),
        _replacing(good, 'Data format version', '1'),
      ]) {
        expect(() => MfcDump.parse(text), throwsFormatException);
        expect(MfcIdentity.parse(text).uid, [0xDE, 0xAD, 0xBE, 0xEF]);
      }
    });

    final good = _firmwareFile();
    final refused = {
      'another file type': _replacing(good, 'Filetype', 'Flipper RFID key'),
      'another card': _replacing(good, 'Device type', 'NTAG/Ultralight'),
      'an unknown size': _replacing(good, 'Mifare Classic type', '8K'),
      'no UID': _without(good, 'UID'),
      'an unknown UID byte': _replacing(good, 'UID', 'DE AD ?? EF'),
      'a short ATQA': _replacing(good, 'ATQA', '04'),
      'no SAK': _without(good, 'SAK'),
      'a version the firmware no longer loads': _replacing(
        good,
        'Version',
        '1',
      ),
    };
    for (final MapEntry(key: what, value: text) in refused.entries) {
      test('is refused for $what', () {
        expect(() => MfcIdentity.parse(text), throwsFormatException);
      });
    }

    test('is not a card when its UID is not', () {
      MfcIdentity identity({
        List<int> uid = const [1, 2, 3, 4],
        List<int> atqa = const [0, 4],
        int sak = 8,
      }) =>
          MfcIdentity(uid: uid, atqa: atqa, sak: sak, type: MfcType.classic1k);

      expect(identity().uid, [1, 2, 3, 4]);
      expect(() => identity(uid: const [1, 2, 3]), throwsArgumentError);
      expect(() => identity(uid: const [1, 2, 3, -1]), throwsArgumentError);
      expect(() => identity(uid: const [1, 2, 3, 0x100]), throwsArgumentError);
      // ATQA and SAK come from a parsed file or the generator, never typed.
      expect(
        () => identity(atqa: const [0, 4, 0]),
        throwsA(isA<AssertionError>()),
      );
      expect(() => identity(sak: 0x100), throwsA(isA<AssertionError>()));
    });
  });

  group('a blank card of a saved one', () {
    test("answers with the card's ATQA and SAK, and keeps nothing else", () {
      final identity = MfcIdentity(
        uid: const [0x04, 0xA1, 0xB2, 0xC3],
        atqa: const [0x00, 0x02],
        sak: 0x88,
        type: MfcType.classic2k,
      );
      final text = MfcDump.blankOf(identity).render();

      expect(_value(text, 'ATQA'), '00 02');
      expect(_value(text, 'SAK'), '88');
      expect(_value(text, 'Mifare Classic type'), '2K');
      expect(
        _value(text, 'Block 0'),
        '04 A1 B2 C3 D4 88 02 00 FF FF FF FF FF FF FF FF',
      );
      expect(
        _value(text, 'Block 127'),
        'FF FF FF FF FF FF FF 07 80 69 FF FF FF FF FF FF',
      );
      expect(_value(text, 'Block 128'), isNull);
    });

    test('of a parsed file has none of its keys or blocks', () {
      final blank = MfcDump.blankOf(MfcIdentity.parse(_firmwareFile()));

      expect(blank.keyOf(0, MfcKeyType.a), 'FFFFFFFFFFFF');
      expect(blank.blocks[2], List.filled(16, 0));
      expect(
        _value(blank.render(), 'Block 0'),
        'DE AD BE EF 22 08 04 00 FF FF FF FF FF FF FF FF',
      );
    });
  });

  group('a card read off the Flipper', () {
    MfcType? typeOf(int sak, {int uidLength = 4}) => MfcIdentity.held(
      uid: List.filled(uidLength, 0x11),
      atqa: const [0x00, 0x04],
      sak: sak,
    )?.type;

    test('is typed by its SAK as the firmware types it', () {
      expect(typeOf(0x08), MfcType.classic1k);
      expect(typeOf(0x88), MfcType.classic1k, reason: 'Infineon 1K');
      expect(typeOf(0x28), MfcType.classic1k, reason: 'SmartMX as a 1K');
      expect(typeOf(0x18), MfcType.classic4k);
      expect(typeOf(0x38), MfcType.classic4k, reason: 'SmartMX as a 4K');
      expect(typeOf(0x09), MfcType.mini, reason: 'not the 1K its bit says');
    });

    test('keeps the ATQA and SAK it answered with', () {
      final identity = MfcIdentity.held(
        uid: const [0x04, 0xA1, 0xB2, 0xC3, 0xD4, 0xE5, 0xF6],
        atqa: const [0x00, 0x44],
        sak: 0x88,
      );

      expect(identity?.uid, [0x04, 0xA1, 0xB2, 0xC3, 0xD4, 0xE5, 0xF6]);
      expect(identity?.atqa, [0x00, 0x44]);
      expect(identity?.sak, 0x88);
    });

    test('is no MIFARE Classic with any other SAK, or a 10-byte UID', () {
      expect(typeOf(0x00), isNull, reason: 'Ultralight');
      expect(typeOf(0x20), isNull, reason: 'DESFire');
      expect(typeOf(0x08, uidLength: 10), isNull);
    });
  });

  test('hex with nothing between its bytes is read whole, or not at all', () {
    expect(compactHexBytes('DEad04'), [0xDE, 0xAD, 0x04]);
    expect(compactHexBytes('DEA'), isNull, reason: 'half a byte');
    expect(compactHexBytes('DE AD'), isNull);
    expect(compactHexBytes('GG'), isNull);
    expect(compactHexBytes(''), isNull);
  });
}
