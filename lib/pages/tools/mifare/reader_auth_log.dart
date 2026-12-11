// `.mfkey32_auths.log`: how a reader's authentications to an emulated MIFARE
// Classic card ended, per sector key.
//
// The Unleashed firmware rewrites it each time a MIFARE Classic emulation
// stops: a line per sector key the reader authenticated to, counting the auths
// that passed, failed, and failed nested, then `End`. No file means this
// firmware does not write one, or could not; a file without `End` was cut
// short. `mfkey32_logger_save_auths` is the other side.
import 'mfc_dump.dart';

const pathReaderAuthLog = '/ext/nfc/.mfkey32_auths.log';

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

  /// Plain auths with a key the dump lacks. These are what `.mfkey32.log`
  /// holds nonces for, two to a line.
  final int failed;

  /// Auths made inside another sector's session with a key the dump lacks.
  /// Their nonce went out encrypted under the dump's key, so emulation cannot
  /// recover that key.
  final int nestedFailed;
}

/// The sector keys [cuid]'s emulation saw, in the file's order, and how many
/// lines were skipped; null when [text] was cut short.
///
/// Counts stop at 255. A line of another card, of a shape this does not know
/// or with a number past an int is skipped and counted: the firmware writes
/// one card per file, so a skipped line is news.
({List<ReaderAuth> auths, int skipped})? parseReaderAuthLog(
  String text, {
  required int cuid,
}) {
  final lines = text
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList();
  if (lines.isEmpty || lines.last != 'End') return null;

  final auths = <ReaderAuth>[];
  var skipped = 0;
  for (final line in lines.take(lines.length - 1)) {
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
  return (auths: auths, skipped: skipped);
}

final _line = RegExp(
  r'^Sec (\d+) key ([AB]) cuid ([0-9a-fA-F]{8}) '
  r'ok (\d+) failed (\d+) nested_failed (\d+)',
);
