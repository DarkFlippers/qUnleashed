// `.mfc_emulation.log`: what a reader did to an emulated MIFARE Classic card.
//
// The Unleashed firmware rewrites it when an emulation stops, if a companion
// app sent [emulationLogRequest] during it: the nonce pairs of the reader's
// failed plain auths in `.mfkey32.log`'s format, then a line per sector key
// the reader authenticated to, counting the auths that passed, failed, and
// failed nested, then `End`. No file means the firmware could not save it; a
// file without `End` was cut short. `mfkey32_logger_save_emulation` is the
// other side.
import 'key_nonce_parser.dart';
import 'mfc_dump.dart';
import 'mfkey32_models.dart';

const pathEmulationLog = '/ext/nfc/.mfc_emulation.log';

/// What the NFC app is sent over RPC DataExchange to save [pathEmulationLog],
/// which also keeps the round's nonces out of the user's `.mfkey32.log`.
/// Firmware that does not know it refuses it.
const emulationLogRequest = 'mfc_emulation_log';

/// How one sector key's auths ended in one emulation.
class ReaderAuth {
  const ReaderAuth({
    required this.sector,
    required this.keyType,
    required this.ok,
    required this.failed,
    required this.nestedFailed,
  });

  final int sector;
  final MfcKeyType keyType;

  /// Auths the dump's key answered: it is the key the reader used.
  final int ok;

  /// Plain auths with a key the dump lacks. The log holds their nonces, two
  /// to a line, as far as the firmware keeps them.
  final int failed;

  /// Auths made inside another sector's session with a key the dump lacks.
  /// Their nonce went out encrypted under the dump's key, so emulation cannot
  /// recover that key.
  final int nestedFailed;
}

/// The sector keys [cuid]'s emulation saw, in the file's order, its nonce
/// lines, and how many lines were skipped; null when [text] was cut short.
///
/// Counts stop at 255. A line of another card, of a shape this does not know
/// or with a number past an int is skipped and counted: the firmware writes
/// one card per file, so a skipped line is news.
({List<ReaderAuth> auths, List<MfKey32Nonce> nonces, int skipped})?
parseReaderAuthLog(String text, {required int cuid}) {
  final lines = text
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList();
  if (lines.isEmpty || lines.last != 'End') return null;

  final auths = <ReaderAuth>[];
  final nonces = <MfKey32Nonce>[];
  var skipped = 0;
  for (final line in lines.take(lines.length - 1)) {
    if (KeyNonceParser.parseLine(line) case final nonce?) {
      nonce.uid == cuid ? nonces.add(nonce) : skipped++;
      continue;
    }
    final match = _line.firstMatch(line);
    final numbers = [
      for (final group in [1, 4, 5, 6]) int.tryParse(match?[group] ?? ''),
    ];
    if (match == null ||
        int.parse(match[3]!, radix: 16) != cuid ||
        numbers.contains(null)) {
      skipped++;
      continue;
    }
    auths.add(
      ReaderAuth(
        sector: numbers[0]!,
        keyType: MfcKeyType.ofLetter(match[2]!)!,
        ok: numbers[1]!,
        failed: numbers[2]!,
        nestedFailed: numbers[3]!,
      ),
    );
  }
  return (auths: auths, nonces: nonces, skipped: skipped);
}

final _line = RegExp(
  r'^Sec (\d+) key ([AB]) cuid ([0-9a-fA-F]{8}) '
  r'ok (\d+) failed (\d+) nested_failed (\d+)',
);
