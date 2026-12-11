// A MIFARE Classic dump in the form the firmware's NFC app saves and loads.
//
// The reader-key wizard builds one from a UID, uploads it for the Flipper to
// emulate, and patches recovered keys into it. It also reads one back: when the
// reader writes to the emulated card the firmware saves a `.shd` beside the
// dump and loads that in its place from then on, so a key patched into the
// `.nfc` alone would never reach the reader.
//
// `mf_classic_save` and `mf_classic_load` in the Unleashed firmware are the
// other side. Its loader scans forward key by key, so the order [MfcDump.render]
// writes is load-bearing; [MfcDump.parse] is order-independent, and of a key
// given twice takes the first, as the loader does.
import 'dart:convert';

/// The card sizes the firmware knows, by the name its files use.
enum MfcType {
  mini('MINI', 5),
  classic1k('1K', 16),
  classic2k('2K', 32),
  classic4k('4K', 40);

  const MfcType(this.fileName, this.sectors);

  /// The `Mifare Classic type:` value.
  final String fileName;
  final int sectors;

  int get blocks => firstBlockOf(sectors);

  /// Sectors 32 and up, on a 4K, hold 16 blocks rather than 4.
  static int firstBlockOf(int sector) =>
      sector < 32 ? sector * 4 : 128 + (sector - 32) * 16;

  static int trailerOf(int sector) => firstBlockOf(sector + 1) - 1;
}

enum MfcKeyType {
  a('A'),
  b('B');

  const MfcKeyType(this.letter);

  /// As the firmware's logs and the app's pages name it.
  final String letter;

  static MfcKeyType? ofLetter(String letter) =>
      values.where((t) => t.letter == letter).firstOrNull;
}

class MfcDump {
  MfcDump._({
    required List<int> uid,
    required List<int> atqa,
    required this.sak,
    required this.type,
    required List<List<int?>> blocks,
  }) : assert(atqa.length == 2),
       assert(blocks.length == type.blocks),
       assert(blocks.every((b) => b.length == 16)),
       uid = List.unmodifiable(uid),
       atqa = List.unmodifiable(atqa),
       blocks = List.unmodifiable(blocks.map(List<int?>.unmodifiable));

  /// A card with [uid] as it leaves the factory, and the UID copied into block
  /// 1 as well - the readers this is built for check it there.
  ///
  /// Every key is FFFFFFFFFFFF behind the transport access bits FF0780. Block 0
  /// takes the layout the firmware's own generator gives it - UID, BCC for a
  /// 4-byte UID, SAK, ATQA low byte first, then FF - and SAK and ATQA are that
  /// generator's for the type. A 2K has no generator to follow.
  factory MfcDump.blank({
    required List<int> uid,
    MfcType type = MfcType.classic1k,
  }) {
    if (uid.length != 4 && uid.length != 7) {
      throw ArgumentError.value(uid.length, 'uid.length', 'not 4 or 7 bytes');
    }
    if (uid.any((b) => b < 0 || b > 0xFF)) {
      throw ArgumentError.value(uid, 'uid', 'not bytes');
    }
    final (atqaLow, sak) = switch (type) {
      MfcType.mini => (0x08, 0x09),
      MfcType.classic1k => (0x04, 0x08),
      MfcType.classic4k => (0x02, 0x18),
      MfcType.classic2k => throw ArgumentError.value(
        type,
        'type',
        'the firmware generates no 2K to copy',
      ),
    };
    final atqa = [0x00, atqaLow | (uid.length == 7 ? 0x40 : 0x00)];

    final block0 = [
      ...uid,
      if (uid.length == 4) uid.reduce((a, b) => a ^ b),
      sak,
      atqa[1],
      atqa[0],
    ];
    block0.addAll(List.filled(16 - block0.length, 0xFF));

    final blocks = List.generate(type.blocks, (_) => List<int?>.filled(16, 0));
    blocks[0] = block0;
    blocks[1] = [...uid, ...List.filled(16 - uid.length, 0)];
    for (var sector = 0; sector < type.sectors; sector++) {
      blocks[MfcType.trailerOf(sector)] = [..._factoryTrailer];
    }
    return MfcDump._(
      uid: uid,
      atqa: atqa,
      sak: sak,
      type: type,
      blocks: blocks,
    );
  }

  /// Reads a file the firmware wrote. Throws [FormatException] naming what is
  /// missing or malformed.
  ///
  /// A `??` byte stays unknown and is written back as `??`: the firmware
  /// writes one for a byte it never read, and loads the block as unread.
  ///
  /// Refuses what the firmware would not load as written: a version before
  /// 2, which it refuses, and a data format before 2, whose keys and blocks
  /// it loads as unknown - written back as current, they would turn known.
  factory MfcDump.parse(String text) {
    final fields = <String, String>{};
    for (final raw in const LineSplitter().convert(text)) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final colon = line.indexOf(':');
      if (colon <= 0) continue;
      // The first wins, as in the firmware's loader, which scans forward.
      fields.putIfAbsent(
        line.substring(0, colon).trim(),
        () => line.substring(colon + 1).trim(),
      );
    }

    String field(String key) =>
        fields[key] ?? (throw FormatException('no "$key"'));
    List<int> bytes(String key, Set<int> counts) {
      final value = _parseBytes(field(key));
      if (value == null ||
          !counts.contains(value.length) ||
          value.any((b) => b == null)) {
        throw FormatException('"$key" is not ${counts.join(' or ')} bytes');
      }
      return value.cast<int>();
    }

    if (field('Filetype') != _fileType) {
      throw const FormatException('not a Flipper NFC file');
    }
    final version = int.tryParse(field('Version'));
    if (version == null || version < _lsbAtqaVersion) {
      throw const FormatException('a version the firmware does not load');
    }
    if (field('Device type') != _deviceType) {
      throw const FormatException('not a MIFARE Classic dump');
    }
    final typeName = field('Mifare Classic type');
    final type = MfcType.values
        .where((t) => t.fileName == typeName)
        .firstOrNull;
    if (type == null) throw FormatException('unknown type "$typeName"');
    final dataFormat = int.tryParse(field('Data format version'));
    if (dataFormat == null || dataFormat < _dataFormatVersion) {
      throw const FormatException('a data format older than 2');
    }

    final uid = bytes('UID', const {4, 7});
    final atqa = bytes('ATQA', const {2});
    final sak = bytes('SAK', const {1}).single;

    final blocks = <List<int?>>[];
    for (var i = 0; i < type.blocks; i++) {
      final block = _parseBytes(field('Block $i'));
      if (block == null || block.length != 16) {
        throw FormatException('"Block $i" is not 16 bytes');
      }
      blocks.add(block);
    }

    return MfcDump._(
      uid: uid,
      // Files up to version 2 kept ATQA low byte first, as the firmware still
      // does in memory; it writes high byte first since.
      atqa: version <= _lsbAtqaVersion ? atqa.reversed.toList() : atqa,
      sak: sak,
      type: type,
      blocks: blocks,
    );
  }

  final List<int> uid;

  /// The UID as the firmware's MFKey logs name the card: its first four bytes,
  /// or the last four of a 7-byte one (`iso14443_3a_get_cuid`).
  /// Arithmetic rather than shifts, which the web build does in 32 signed
  /// bits.
  int get cuid =>
      uid.sublist(uid.length - 4).fold(0, (value, byte) => value * 256 + byte);

  /// The UID as one run of upper-case hex, as file names carry it.
  String get uidHex => _hex(uid, separator: '');

  /// High byte first, as files from version 3 on hold it.
  final List<int> atqa;
  final int sak;
  final MfcType type;

  /// Every block, `null` for a byte the file left unknown.
  final List<List<int?>> blocks;

  /// The key as 12 upper-case hex digits - `formatMifareKey`'s spelling - or
  /// null when the file left a byte of it unknown.
  String? keyOf(int sector, MfcKeyType keyType) {
    final trailer = blocks[_trailerIndex(sector)];
    final offset = _keyOffset(keyType);
    final key = trailer.sublist(offset, offset + _keyBytes);
    return key.contains(null) ? null : _hex(key, separator: '');
  }

  /// This dump with [key], 12 hex digits, as [sector]'s key A or B. Nothing
  /// else changes.
  MfcDump withKey(int sector, MfcKeyType keyType, String key) {
    if (!_keyPattern.hasMatch(key)) {
      throw ArgumentError.value(key, 'key', 'not 12 hex digits');
    }
    final index = _trailerIndex(sector);
    final trailer = [...blocks[index]];
    final offset = _keyOffset(keyType);
    for (var i = 0; i < _keyBytes; i++) {
      trailer[offset + i] = int.parse(
        key.substring(2 * i, 2 * i + 2),
        radix: 16,
      );
    }
    return MfcDump._(
      uid: uid,
      atqa: atqa,
      sak: sak,
      type: type,
      blocks: [
        ...blocks.sublist(0, index),
        trailer,
        ...blocks.sublist(index + 1),
      ],
    );
  }

  /// The file, in the field order the firmware's loader reads.
  String render() {
    final buffer = StringBuffer()
      ..writeln('Filetype: $_fileType')
      ..writeln('Version: $_formatVersion')
      ..writeln('Device type: $_deviceType')
      ..writeln('# UID is common for all formats')
      ..writeln('UID: ${_hex(uid)}')
      ..writeln('# ISO14443-3A specific data')
      ..writeln('ATQA: ${_hex(atqa)}')
      ..writeln('SAK: ${_hex([sak])}')
      ..writeln('# Mifare Classic specific data')
      ..writeln('Mifare Classic type: ${type.fileName}')
      ..writeln('Data format version: $_dataFormatVersion')
      ..writeln("# Mifare Classic blocks, '??' means unknown data");
    for (var i = 0; i < blocks.length; i++) {
      buffer.writeln('Block $i: ${_hex(blocks[i])}');
    }
    return buffer.toString();
  }

  int _trailerIndex(int sector) {
    if (sector < 0 || sector >= type.sectors) {
      throw RangeError.range(sector, 0, type.sectors - 1, 'sector');
    }
    return MfcType.trailerOf(sector);
  }

  static int _keyOffset(MfcKeyType keyType) =>
      keyType == MfcKeyType.a ? 0 : 16 - _keyBytes;
}

const _fileType = 'Flipper NFC device';
const _deviceType = 'Mifare Classic';

/// `NFC_UNIFIED_FORMAT_VERSION`, what the firmware writes today.
const _formatVersion = 4;

/// `NFC_LSB_ATQA_FORMAT_VERSION`: the last version with ATQA low byte first.
const _lsbAtqaVersion = 2;

/// `mf_classic_data_format_version`. Below it the firmware loads every key
/// and block as unknown.
const _dataFormatVersion = 2;

const _keyBytes = 6;

/// Key A and key B FFFFFFFFFFFF, access bits FF0780, user byte 69.
const _factoryTrailer = [
  0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, //
  0xFF, 0x07, 0x80, 0x69, //
  0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, //
];

final _keyPattern = RegExp(r'^[0-9A-Fa-f]{12}$');
final _bytePattern = RegExp(r'^[0-9A-Fa-f]{2}$');
final _whitespace = RegExp(r'\s+');

/// `04 A1 ?? 0B` to bytes with `null` for `??`, or null when [value] is not
/// that shape.
List<int?>? _parseBytes(String value) {
  final bytes = <int?>[];
  for (final piece in value.split(_whitespace)) {
    if (piece.isEmpty) continue;
    if (piece == '??') {
      bytes.add(null);
    } else if (_bytePattern.hasMatch(piece)) {
      bytes.add(int.parse(piece, radix: 16));
    } else {
      return null;
    }
  }
  return bytes.isEmpty ? null : bytes;
}

/// Upper-case hex, `??` for an unknown byte: FlipperFormat's spelling.
String _hex(List<int?> bytes, {String separator = ' '}) => bytes
    .map(
      (b) =>
          b == null ? '??' : b.toRadixString(16).toUpperCase().padLeft(2, '0'),
    )
    .join(separator);
