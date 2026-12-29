import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../components/archive/category.dart';
import '../../components/codec/fap/info.dart';
import '../../components/path.dart';

/// What kind of file this app takes a file from outside for.
sealed class IncomingContent {
  const IncomingContent(this.name);

  /// One segment of a path, with the extension the Flipper knows the file by.
  final String name;
}

/// One the editor opens.
class ArchiveFile extends IncomingContent {
  const ArchiveFile(super.name, this.category);

  final ArchiveCategory category;
}

/// A `.fap`: nothing to edit, only to install.
class AppFile extends IncomingContent {
  const AppFile(super.name);
}

/// The extensions [identifyIncoming] answers something for, as they are said
/// to a user.
final List<String> incomingExtensions = [
  // A set, because two of the categories are `.sub`.
  ...{
    for (final category in ArchiveCategory.values)
      for (final extension in category.extensions) '.$extension',
  },
  '.fap',
];

/// What the first line of a file says it is, and the extension that goes with
/// it. The firmware's own spellings: `SUBGHZ_KEY_FILE_TYPE`,
/// `SUBGHZ_RAW_FILE_TYPE`, `NFC_FILE_HEADER`, `LFRFID_DICT_FILETYPE`,
/// `T5577_FILE_TYPE`, `IBUTTON_FILE_TYPE`, `INFRARED_FILE_HEADER` and
/// `INFRARED_LIBRARY_HEADER`.
const Map<String, String> _extensionByType = {
  'Flipper SubGhz Key File': 'sub',
  'Flipper SubGhz RAW File': 'sub',
  'Flipper NFC device': 'nfc',
  'Flipper RFID key': 'rfid',
  'Flipper T5577 dump': 't5577',
  'Flipper iButton key': 'ibtn',
  'IR signals file': 'ir',
  'IR library file': 'ir',
};

/// What kind of file [bytes] are, called [rawName] where they came from. Null
/// for what is no Flipper file.
///
/// The extension decides, except where another app has changed it: a
/// messenger may drop the name altogether, and a browser may add `.txt` to a
/// file of a type it does not know. There the contents decide, and the name
/// gets the extension back.
IncomingContent? identifyIncoming(String? rawName, Uint8List bytes) {
  final name = _bareName(rawName);
  final extension = _extensionOf(name);
  final named = _content(name, extension);
  // Not for the others: a `.sub` with a broken first line is what the editor
  // is there to mend.
  if (named != null && extension != 'txt') return named;
  final said = _extensionInside(bytes);
  return said == null ? named : _content(_withExtension(name, said), said);
}

IncomingContent? _content(String name, String extension) {
  // Only here, where the name has its extension. A dot at the end of a name
  // that lost it is for [_withExtension], and the rule would make it a `_`.
  final safe = sanitizePathSegment(name);
  if (extension == 'fap') return AppFile(safe);
  final category = ArchiveCategory.fromExtension(extension);
  return category == null ? null : ArchiveFile(safe, category);
}

/// In small letters, and empty when there is none.
String _extensionOf(String name) {
  final dot = name.lastIndexOf('.');
  return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
}

String? _extensionInside(Uint8List bytes) {
  if (FapInfo.parse(bytes)?.manifest != null) return 'fap';
  final head = utf8.decode(
    Uint8List.sublistView(bytes, 0, math.min(bytes.length, 256)),
    allowMalformed: true,
  );
  final type = RegExp(r'^\uFEFF?\s*Filetype:[ \t]*([^\r\n]*)')
      .firstMatch(head)?[1];
  return _extensionByType[type?.trim()];
}

/// `Gate.sub.txt` and `Gate.` are both `Gate.sub`.
String _withExtension(String name, String extension) {
  final dot = name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name;
  return stem.toLowerCase().endsWith('.$extension') ? stem : '$stem.$extension';
}

/// [raw] as one name: another app may have chosen it, so it can hold a path or
/// be a path's `..`. What else a file system refuses is [_content]'s to replace.
String _bareName(String? raw) {
  final last = (raw ?? '').split(RegExp(r'[/\\]')).last;
  // A name that starts with a dot is hidden, here and on the Flipper.
  final name = last.trim().replaceFirst(RegExp(r'^[.\s]+'), '');
  return name.isEmpty ? 'file' : name;
}
