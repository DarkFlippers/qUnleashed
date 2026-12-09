import 'dart:io' as io;

import 'category.dart';

class ArchiveKeyMeta {
  const ArchiveKeyMeta({this.protocol, this.extra, this.meta = const {}});
  final String? protocol;
  final String? extra;
  final Map<String, String> meta;
}

Future<ArchiveKeyMeta?> parseArchiveKeyMeta(
  ArchiveCategory cat,
  String? localPath,
) async {
  if (localPath == null || localPath.isEmpty) return null;
  try {
    final file = io.File(localPath);
    if (!await file.exists()) return null;
    final content = await file.readAsString();
    return parseArchiveKeyMetaContent(cat, content);
  } catch (_) {
    return null;
  }
}

ArchiveKeyMeta parseArchiveKeyMetaContent(ArchiveCategory cat, String content) {
  final lines = content.split('\n').map((l) => l.trim()).toList();
  switch (cat) {
    case ArchiveCategory.nfc:
      return _parseNfc(lines);
    case ArchiveCategory.rfid:
      return _parseRfid(lines);
    case ArchiveCategory.infrared:
      return _parseInfrared(lines);
    case ArchiveCategory.subghz:
    case ArchiveCategory.wardriving:
      return _parseSubGhz(lines);
    case ArchiveCategory.badusb:
      return _parseBadUsb(lines);
    case ArchiveCategory.ibutton:
      return _parseIButton(lines);
    case ArchiveCategory.javascript:
      return const ArchiveKeyMeta();
  }
}

String? _field(List<String> lines, String key) {
  final prefix = '$key:';
  for (final line in lines) {
    if (line.startsWith(prefix)) {
      final v = line.substring(prefix.length).trim();
      if (v.isNotEmpty) return v;
    }
  }
  return null;
}

ArchiveKeyMeta _parseNfc(List<String> lines) {
  final deviceType = _field(lines, 'Device type');
  final uid = _field(lines, 'UID');
  final mifareType =
      _field(lines, 'Mifare Classic type') ??
      _field(lines, 'Mifare type') ??
      _field(lines, 'NTAG type');

  final typeLabel = (deviceType != null && mifareType != null)
      ? '$deviceType $mifareType'
      : deviceType ?? mifareType;

  return ArchiveKeyMeta(
    protocol: typeLabel,
    extra: uid,
    meta: {'device_type': ?deviceType, 'uid': ?uid, 'mifare_type': ?mifareType},
  );
}

ArchiveKeyMeta _parseRfid(List<String> lines) {
  if (_field(lines, 'Filetype') == _t5577FileType) return _parseT5577(lines);
  final keyType = _field(lines, 'Key type');
  final data = _field(lines, 'Data');
  final bit = _field(lines, 'Bit');
  return ArchiveKeyMeta(
    protocol: keyType,
    extra: data,
    meta: {'key_type': ?keyType, 'data': ?data, 'bit': ?bit},
  );
}

/// The `Filetype:` a T5577 dump opens with. `T5577_FILE_TYPE` in the
/// firmware's `lib/lfrfid/tools/t5577_file.c`.
const _t5577FileType = 'Flipper T5577 dump';

/// A T5577 dump, which the rfid category lists beside the cards: the type is
/// the chip, and the data is the modulation and bit rate its configuration
/// word sets, decoded from block 0.
///
/// Not from the comment the firmware writes above the blocks, which is a
/// different summary: it names ASK/Manchester only at the rates its reader
/// follows, gives anything else as the masked modulation field, and is
/// optional besides.
///
/// The firmware's `documentation/file_formats/T5577FileFormat.md` is the
/// format.
ArchiveKeyMeta _parseT5577(List<String> lines) {
  const type = 'T5577';
  final config = _t5577Config(lines);
  final summary = config == null ? null : _t5577Summary(config);
  return ArchiveKeyMeta(
    protocol: type,
    extra: summary,
    meta: {'key_type': type, 'data': ?summary},
  );
}

/// Page 0 block 0, or null when the dump has nothing for it.
///
/// A block the `blocks read` list does not name is padding whatever its key
/// holds, and zero is not a configuration - it is what a failed read leaves -
/// so neither is summarised as one.
int? _t5577Config(List<String> lines) {
  final read = _field(lines, 'Page 0 blocks read');
  if (read == null || !read.split(RegExp(r'\s+')).contains('0')) return null;
  final hex = _field(lines, 'Page 0 Block 0')?.replaceAll(' ', '');
  if (hex == null || hex.length != 8) return null;
  final word = int.tryParse(hex, radix: 16);
  return word == 0 ? null : word;
}

/// Modulation and bit rate, as `Manchester RF/64`: the names and the reading
/// of the T5577 app's own dump view, `applications/system/t5577/views/`
/// `t5577_dump_view.c` in the firmware, so the list and the app agree. Where
/// they differ: for PSK the app's modulation row adds the carrier, as
/// `PSK1 RF/2`, where this gives the bit rate as it does for any other.
///
/// The cases are `LFRFID_T5577_MODULATION_*` from the firmware's
/// `lib/lfrfid/tools/t5577.h` shifted down by 12, and the rates are indexed by
/// `LFRFID_T5577_BITRATE_*` shifted down by `LFRFID_T5577_BITRATE_SHIFT`. Read
/// as basic mode whatever the X-mode bit says, as the app reads it.
///
/// The modulation is compared as the whole field: diphase is Manchester and
/// biphase together. A value the chip leaves reserved is no modulation, and
/// gives no summary rather than one the app would call "reserved".
String? _t5577Summary(int config) {
  final modulation = switch ((config >> 12) & 0x1F) {
    0x00 => 'Direct',
    0x01 => 'PSK1',
    0x02 => 'PSK2',
    0x03 => 'PSK3',
    0x04 => 'FSK1',
    0x05 => 'FSK2',
    0x06 => 'FSK1a',
    0x07 => 'FSK2a',
    0x08 => 'Manchester',
    0x10 => 'Biphase',
    0x18 => 'Diphase',
    _ => null,
  };
  if (modulation == null) return null;
  const rates = [8, 16, 32, 40, 50, 64, 100, 128];
  return '$modulation RF/${rates[(config >> 18) & 0x7]}';
}

ArchiveKeyMeta _parseInfrared(List<String> lines) {
  final protocols = <String>{};
  int signalCount = 0;
  for (final line in lines) {
    if (line.startsWith('name:')) signalCount++;
    if (line.startsWith('protocol:')) {
      final v = line.substring('protocol:'.length).trim();
      if (v.isNotEmpty && v.toLowerCase() != 'raw') protocols.add(v);
    }
  }
  final protocolsLabel = protocols.isEmpty ? null : protocols.join(', ');
  return ArchiveKeyMeta(
    protocol: protocolsLabel,
    extra: signalCount > 0 ? '$signalCount' : null,
    meta: {
      if (signalCount > 0) 'signals': '$signalCount',
      'protocols': ?protocolsLabel,
    },
  );
}

ArchiveKeyMeta _parseSubGhz(List<String> lines) {
  final freqStr = _field(lines, 'Frequency');
  final protocol = _field(lines, 'Protocol');
  final rawPreset = _field(lines, 'Preset');
  final hasRaw = lines.any((l) => l.startsWith('RAW_Data:'));

  String? freqLabel;
  if (freqStr != null) {
    final hz = int.tryParse(freqStr);
    if (hz != null) {
      final mhz = hz / 1000000.0;
      final formatted = mhz == mhz.truncateToDouble()
          ? mhz.toInt().toString()
          : mhz.toStringAsFixed(3);
      freqLabel = '$formatted MHz';
    }
  }

  final preset = rawPreset?.replaceFirst(
    RegExp(r'^FuriHalSubGhzPreset', caseSensitive: false),
    '',
  );

  String? modulation;
  if (rawPreset != null) {
    final p = rawPreset.toLowerCase();
    if (p.contains('ook')) {
      modulation = 'OOK';
    } else if (p.contains('fm') || p.contains('2fsk') || p.contains('4fsk')) {
      modulation = 'FM';
    } else {
      modulation = null;
    }
  }

  return ArchiveKeyMeta(
    protocol: protocol,
    extra: freqLabel,
    meta: {
      'frequency': ?freqStr,
      'frequency_label': ?freqLabel,
      'protocol': ?protocol,
      'preset': ?preset,
      'modulation': ?modulation,
      if (hasRaw) 'has_raw': '1',
    },
  );
}

ArchiveKeyMeta _parseBadUsb(List<String> lines) {
  String? comment;
  var lineCount = 0;
  for (final line in lines) {
    if (line.isEmpty) continue;
    if (line.startsWith('REM ') || line.startsWith('REM\t')) {
      if (comment == null) {
        final c = line.substring(4).trim();
        if (c.isNotEmpty && c.length <= 80) comment = c;
      }
    } else {
      lineCount++;
    }
  }
  return ArchiveKeyMeta(
    protocol: 'DuckyScript',
    extra: comment,
    meta: {'kind': 'DuckyScript', 'lines': '$lineCount', 'comment': ?comment},
  );
}

ArchiveKeyMeta _parseIButton(List<String> lines) {
  final keyType = _field(lines, 'Key type');
  return ArchiveKeyMeta(
    protocol: keyType,
    extra: null,
    meta: {'key_type': ?keyType},
  );
}
