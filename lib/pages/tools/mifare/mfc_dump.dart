// A MIFARE Classic dump in the form the firmware's NFC app saves and loads.
//
// The reader-key wizard builds one from a card's identity, uploads it for the Flipper to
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
import 'dart:math' show Random;

import 'package:flutter/foundation.dart';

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

/// A sector key, as a reader names it in an auth.
typedef ReaderSlot = (int, MfcKeyType);

enum MfcKeyType {
  a('A'),
  b('B');

  const MfcKeyType(this.letter);

  /// As the firmware's logs and the app's pages name it.
  final String letter;

  static MfcKeyType? ofLetter(String letter) =>
      values.where((t) => t.letter == letter).firstOrNull;
}

/// What a reader sees of a card before it authenticates. All the reader-key
/// wizard takes from a saved dump: never its keys or blocks.
class MfcIdentity {
  MfcIdentity({
    required List<int> uid,
    required List<int> atqa,
    required this.sak,
    required this.type,
  }) : assert(atqa.length == 2),
       assert([...atqa, sak].every((b) => b >= 0 && b <= 0xFF)),
       uid = List.unmodifiable(uid),
       atqa = List.unmodifiable(atqa) {
    // A UID may be typed; ATQA and SAK come from a file, the generator or a
    // card read, already bytes.
    if (uid.length != 4 && uid.length != 7) {
      throw ArgumentError.value(uid.length, 'uid.length', 'not 4 or 7 bytes');
    }
    if (uid.any((b) => b < 0 || b > 0xFF)) {
      throw ArgumentError.value(uid, 'uid', 'not bytes');
    }
  }

  /// The UID as one run of upper-case hex, as file names carry it.
  String get uidHex => fileHex(uid, separator: '');

  /// [uid] has 0x88 where a cascade level starts, which a reader reads as
  /// the cascade tag: no card has it (`nfc_data_generator.c` never makes
  /// one).
  static bool hasCascadeTag(List<int> uid) =>
      uid.isNotEmpty && (uid[0] == 0x88 || (uid.length == 7 && uid[3] == 0x88));

  /// A random UID of [length] bytes, 4 or 7, one a real tag could have. Any
  /// other length throws an [ArgumentError].
  ///
  /// A 7-byte UID is rolled as the firmware's own generator rolls one
  /// (`nfc_generate_mf_classic_uid`): its first byte is the maker's, NXP's
  /// 0x04, the rest are random, and the fourth is made odd so that it is
  /// never the cascade tag. A 4-byte UID has no maker's byte, so all four are
  /// random, the first never one of [_notFirstOfFour].
  static List<int> randomUid(int length, Random random) {
    if (length == 7) {
      final uid = [0x04, for (var i = 1; i < 7; i++) random.nextInt(0x100)];
      uid[3] |= 0x01;
      return uid;
    }
    if (length != 4) {
      throw ArgumentError.value(length, 'length', 'not 4 or 7 bytes');
    }
    // One of the bytes left over, each as likely: each byte set apart, in
    // order, pushes the roll past itself.
    var first = random.nextInt(0x100 - _notFirstOfFour.length);
    for (final apart in _notFirstOfFour) {
      if (first >= apart) first++;
    }
    return [first, for (var i = 1; i < 4; i++) random.nextInt(0x100)];
  }

  /// What a 4-byte UID never starts with, in ascending order (NXP AN10927,
  /// Table 1): 0x08 says the other three are rolled again at every power-up,
  /// 0x88 is the cascade tag, 0xF8 is reserved.
  static const _notFirstOfFour = [0x08, 0x88, 0xF8];

  /// [uid] with the ATQA and SAK the firmware's own generator gives [type].
  /// Throws [ArgumentError] for a 2K, which has no generator to follow.
  factory MfcIdentity.generated({
    required List<int> uid,
    MfcType type = MfcType.classic1k,
  }) {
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
    return MfcIdentity(
      uid: uid,
      atqa: [0x00, atqaLow | (uid.length == 7 ? 0x40 : 0x00)],
      sak: sak,
      type: type,
    );
  }

  /// A card held to the Flipper as a MIFARE Classic, typed by its SAK as the
  /// firmware types it; null for a SAK or a UID no Classic has. A Plus 2K in
  /// SL1 reads as a 1K: only its ATS tells them apart.
  static MfcIdentity? held({
    required List<int> uid,
    required List<int> atqa,
    required int sak,
  }) {
    final type = switch (sak) {
      // Mini shares the 1K bit.
      0x09 => MfcType.mini,
      _ when sak & 0x10 != 0 => MfcType.classic4k,
      _ when sak & 0x08 != 0 => MfcType.classic1k,
      _ => null,
    };
    if (type == null || (uid.length != 4 && uid.length != 7)) return null;
    return MfcIdentity(uid: uid, atqa: atqa, sak: sak, type: type);
  }

  /// The identity a file the firmware wrote holds. Throws [FormatException]
  /// naming what is missing or malformed; the blocks are not read, so a dump
  /// [MfcDump.parse] refuses for them still gives its card.
  factory MfcIdentity.parse(String text) => MfcIdentity._of(_fieldsOf(text));

  factory MfcIdentity._of(Map<String, String> fields) {
    if (_field(fields, 'Filetype') != _fileType) {
      throw const FormatException('not a Flipper NFC file');
    }
    final version = int.tryParse(_field(fields, 'Version'));
    if (version == null || version < _lsbAtqaVersion) {
      throw const FormatException('a version the firmware does not load');
    }
    if (_field(fields, 'Device type') != _deviceType) {
      throw const FormatException('not a MIFARE Classic dump');
    }
    final typeName = _field(fields, 'Mifare Classic type');
    final type = MfcType.values
        .where((t) => t.fileName == typeName)
        .firstOrNull;
    if (type == null) throw FormatException('unknown type "$typeName"');

    final atqa = _bytesOf(fields, 'ATQA', const {2});
    return MfcIdentity(
      uid: _bytesOf(fields, 'UID', const {4, 7}),
      // Files up to version 2 kept ATQA low byte first, as the firmware still
      // does in memory; it writes high byte first since.
      atqa: version <= _lsbAtqaVersion ? atqa.reversed.toList() : atqa,
      sak: _bytesOf(fields, 'SAK', const {1}).single,
      type: type,
    );
  }

  final List<int> uid;

  /// High byte first, as files from version 3 on hold it.
  final List<int> atqa;
  final int sak;
  final MfcType type;
}

class MfcDump {
  MfcDump._({required this.identity, required List<List<int?>> blocks})
    : assert(blocks.length == identity.type.blocks),
      assert(blocks.every((b) => b.length == 16)),
      blocks = List.unmodifiable(blocks.map(List<int?>.unmodifiable));

  /// [MfcDump.blankOf] a card with [uid] and the generator's ATQA and SAK for
  /// [type].
  @visibleForTesting
  factory MfcDump.blank({
    required List<int> uid,
    MfcType type = MfcType.classic1k,
  }) => MfcDump.blankOf(MfcIdentity.generated(uid: uid, type: type));

  /// A card that answers as [identity] does, as it leaves the factory, and the
  /// UID copied into block 1 as well - the readers this is built for check it
  /// there.
  ///
  /// Every key is FFFFFFFFFFFF behind the transport access bits FF0780. Block 0
  /// takes the layout the firmware's own generator gives it: UID, BCC for a
  /// 4-byte UID, SAK, ATQA low byte first, then FF.
  factory MfcDump.blankOf(MfcIdentity identity) {
    final MfcIdentity(:uid, :atqa, :sak, :type) = identity;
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
    return MfcDump._(identity: identity, blocks: blocks);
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
    final fields = _fieldsOf(text);
    final identity = MfcIdentity._of(fields);
    final dataFormat = int.tryParse(_field(fields, 'Data format version'));
    if (dataFormat == null || dataFormat < _dataFormatVersion) {
      throw const FormatException('a data format older than 2');
    }

    final blocks = <List<int?>>[];
    for (var i = 0; i < identity.type.blocks; i++) {
      final block = _parseBytes(_field(fields, 'Block $i'));
      if (block == null || block.length != 16) {
        throw FormatException('"Block $i" is not 16 bytes');
      }
      blocks.add(block);
    }

    return MfcDump._(identity: identity, blocks: blocks);
  }

  /// What the card answers a reader with before it authenticates.
  final MfcIdentity identity;

  List<int> get uid => identity.uid;

  /// High byte first, as files from version 3 on hold it.
  List<int> get atqa => identity.atqa;
  int get sak => identity.sak;
  MfcType get type => identity.type;

  /// The UID as the firmware's MFKey logs name the card: its first four bytes,
  /// or the last four of a 7-byte one (`iso14443_3a_get_cuid`).
  /// Arithmetic rather than shifts, which the web build does in 32 signed
  /// bits.
  int get cuid =>
      uid.sublist(uid.length - 4).fold(0, (value, byte) => value * 256 + byte);

  String get uidHex => identity.uidHex;

  /// Every block, `null` for a byte the file left unknown.
  final List<List<int?>> blocks;

  /// The key as 12 upper-case hex digits - `formatMifareKey`'s spelling - or
  /// null when the file left a byte of it unknown.
  String? keyOf(int sector, MfcKeyType keyType) {
    final trailer = blocks[_trailerIndex(sector)];
    final offset = _keyOffset(keyType);
    final key = trailer.sublist(offset, offset + _keyBytes);
    return key.contains(null) ? null : fileHex(key, separator: '');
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
      identity: identity,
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
      ..writeln('UID: ${fileHex(uid)}')
      ..writeln('# ISO14443-3A specific data')
      ..writeln('ATQA: ${fileHex(atqa)}')
      ..writeln('SAK: ${fileHex([sak])}')
      ..writeln('# Mifare Classic specific data')
      ..writeln('Mifare Classic type: ${type.fileName}')
      ..writeln('Data format version: $_dataFormatVersion')
      ..writeln("# Mifare Classic blocks, '??' means unknown data");
    for (var i = 0; i < blocks.length; i++) {
      buffer.writeln('Block $i: ${fileHex(blocks[i])}');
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

/// A file's `Key: value` lines. Of a key given twice the first wins, as in the
/// firmware's loader, which scans forward.
Map<String, String> _fieldsOf(String text) {
  final fields = <String, String>{};
  for (final raw in const LineSplitter().convert(text)) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    final colon = line.indexOf(':');
    if (colon <= 0) continue;
    fields.putIfAbsent(
      line.substring(0, colon).trim(),
      () => line.substring(colon + 1).trim(),
    );
  }
  return fields;
}

String _field(Map<String, String> fields, String key) =>
    fields[key] ?? (throw FormatException('no "$key"'));

/// [key]'s value: as many bytes as one of [counts], none unknown.
List<int> _bytesOf(Map<String, String> fields, String key, Set<int> counts) {
  final value = _parseBytes(_field(fields, key));
  if (value == null ||
      !counts.contains(value.length) ||
      value.any((b) => b == null)) {
    throw FormatException('"$key" is not ${counts.join(' or ')} bytes');
  }
  return value.cast<int>();
}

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

/// The bytes [hex] spells with nothing between them; null unless it is whole
/// bytes of hex.
List<int>? compactHexBytes(String hex) {
  if (hex.length.isOdd || !_hexDigits.hasMatch(hex)) {
    return null;
  }
  return [
    for (var i = 0; i < hex.length; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16),
  ];
}

final _hexDigits = RegExp(r'^[0-9a-fA-F]+$');

/// Upper-case hex, `??` for an unknown byte: FlipperFormat's spelling, as a
/// saved file shows bytes.
String fileHex(List<int?> bytes, {String separator = ' '}) => bytes
    .map(
      (b) =>
          b == null ? '??' : b.toRadixString(16).toUpperCase().padLeft(2, '0'),
    )
    .join(separator);
