import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../components/archive/category.dart';
import '../../components/codec/fap/info.dart';
import '../../components/path.dart';

/// What a file from another app is, to this one.
sealed class IncomingContent {
  const IncomingContent(this.name);

  /// Safe as one segment of a path, with the extension the Flipper knows the
  /// file by.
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
  for (final category in ArchiveCategory.values)
    // Wardriving is `.sub` files in a folder of their own.
    if (category != ArchiveCategory.wardriving)
      for (final extension in category.extensions) '.$extension',
  '.fap',
];

/// What the first line of a file says it is, and the extension that goes with
/// it. The firmware's own spellings: `SUBGHZ_KEY_FILE_TYPE`,
/// `SUBGHZ_RAW_FILE_TYPE`, `NFC_FILE_HEADER`, `LFRFID_DICT_FILETYPE`,
/// `T5577_FILE_TYPE`, `IBUTTON_FILE_TYPE`, `INFRARED_FILE_HEADER` and
/// `INFRARED_LIBRARY_HEADER`.
const Map<String, String> _extensionOf = {
  'Flipper SubGhz Key File': 'sub',
  'Flipper SubGhz RAW File': 'sub',
  'Flipper NFC device': 'nfc',
  'Flipper RFID key': 'rfid',
  'Flipper T5577 dump': 't5577',
  'Flipper iButton key': 'ibtn',
  'IR signals file': 'ir',
  'IR library file': 'ir',
};

/// What [bytes] are, called [rawName] by the app they came from; null for
/// what is no Flipper file.
///
/// The extension decides, except where another app has changed it: a
/// messenger may drop the name altogether, and a browser may add `.txt` to a
/// file of a type it does not know. There the contents decide, and the name
/// gets the extension back.
IncomingContent? identifyIncoming(String? rawName, Uint8List bytes) {
  final name = _safeName(rawName);
  final extension = _extensionIn(name);
  // Not for the others: a `.sub` with a broken first line is what the editor
  // is there to mend.
  final asked = extension == null || extension == 'txt';
  final said = asked ? _extensionInside(bytes) : null;
  if (said != null) return _content(_withExtension(name, said), said);
  return extension == null ? null : _content(name, extension);
}

IncomingContent? _content(String name, String extension) {
  if (extension == 'fap') return AppFile(name);
  final category = ArchiveCategory.fromExtension(extension);
  return category == null ? null : ArchiveFile(name, category);
}

/// The extension of [name] in small letters, null when it is none of ours.
String? _extensionIn(String name) {
  final dot = name.lastIndexOf('.');
  if (dot < 0) return null;
  final extension = name.substring(dot + 1).toLowerCase();
  return extension == 'fap' || ArchiveCategory.fromExtension(extension) != null
      ? extension
      : null;
}

String? _extensionInside(Uint8List bytes) {
  if (FapInfo.parse(bytes)?.manifest != null) return 'fap';
  final head = utf8.decode(
    Uint8List.sublistView(bytes, 0, math.min(bytes.length, 256)),
    allowMalformed: true,
  );
  final type = RegExp(r'^\uFEFF?\s*Filetype:[ \t]*([^\r\n]*)')
      .firstMatch(head)?[1];
  return _extensionOf[type?.trim()];
}

/// `Gate.sub.txt` and `Gate.` are both `Gate.sub`.
String _withExtension(String name, String extension) {
  final dot = name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name;
  return stem.toLowerCase().endsWith('.$extension') ? stem : '$stem.$extension';
}

/// Leaves room for an extension in the 255 bytes a file name may have on
/// Android.
const int _maxNameBytes = 200;

/// [raw] as one name in this app's own folder: another app chose it, so it can
/// hold a path, be a path's `..`, or be as long as it likes.
String _safeName(String? raw) {
  final last = (raw ?? '').split(RegExp(r'[/\\]')).last;
  // A name that starts with a dot is hidden, here and on the Flipper.
  final name = sanitizePathSegment(last).replaceFirst(RegExp(r'^[.\s]+'), '');
  if (name.isEmpty) return 'file';
  final dot = name.lastIndexOf('.');
  final tail = dot > 0 && name.length - dot <= 10 ? name.substring(dot) : '';
  final stem = StringBuffer();
  var room = _maxNameBytes - utf8.encode(tail).length;
  for (final rune in name.substring(0, name.length - tail.length).runes) {
    final char = String.fromCharCode(rune);
    room -= utf8.encode(char).length;
    if (room < 0) break;
    stem.write(char);
  }
  return '$stem$tail';
}
