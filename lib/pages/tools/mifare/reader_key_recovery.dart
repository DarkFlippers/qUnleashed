// Recovering the keys a reader used from its nonce lines.
//
// Recover runs this on every sector key in `.mfkey32.log`; the reader-key
// wizard runs it on the nonce lines of one emulation's `.mfc_emulation.log`.
// One loop for both, so a fix to how halves are paired reaches both.
import '../../../services/logging.dart';
import 'known_key_filter.dart';
import 'mfkey32_models.dart';
import 'mfkey32_recoverer.dart';

/// What the lines of one sector key yielded.
class ReaderRecovery {
  const ReaderRecovery._({
    required this.keys,
    required this.attacked,
    required this.stopped,
    required this.failure,
  });

  /// Each distinct key, in the order found: the order the reader used them
  /// when no dictionary answers, since a dictionary is asked of halves ahead
  /// of the one being cracked.
  final List<BigInt> keys;

  /// Whether any attack was attempted, whatever it gave. False when every
  /// key came from the dictionaries, or no half had a partner.
  final bool attacked;

  /// Cut short by `shouldStop`, so a line not reached might hold another key.
  final bool stopped;

  /// The attack that threw. The lines after it were given up, and counted.
  final ({Object error, StackTrace stack})? failure;
}

/// Works through every line of one card's sector key - [group] as
/// `groupReaderNonces` makes one: not empty, no line twice - giving each
/// distinct key among them to [onKey] once.
///
/// [filterOver] builds the filter of keys found so far, which is what spares a
/// key on fifty lines fifty attacks; one that throws costs that saving, not
/// the run. [logTag] names the caller in the log.
///
/// Each half of a line is one authentication, and is checked on its own:
/// against the keys this sector key has yielded so far, then against the
/// dictionaries. Checking the other half even when one is already open is
/// what finds a known key that only ever shared a line with another.
///
/// The halves neither opens are cracked, each at most once, against the ones
/// after it. The first check is what keeps a reader that used one key on
/// fifty lines to one attack - see the comments there.
Future<ReaderRecovery> recoverReaderKeys(
  List<MfKey32Nonce> group, {
  required MfKey32Recoverer recoverer,
  required KnownKeyFilter Function(Iterable<String> keys) filterOver,
  KnownKeyFilter dictionaries = const NoKnownKeys(),
  void Function(BigInt key)? onKey,
  void Function(int lines)? onLines,
  bool Function()? shouldStop,
  required String logTag,
}) async {
  final first = group.first;
  final found = <BigInt>{};
  KnownKeyFilter inHand = const NoKnownKeys();
  void add(BigInt key) {
    if (!found.add(key)) return;
    onKey?.call(key);
    inHand.dispose();
    try {
      inHand = filterOver(found.map((k) => formatMifareKey(k.toInt())));
    } catch (e, st) {
      LogService.warn(
        '[$logTag] filter over found reader keys unavailable: '
        '${LogService.describe(e, st)}',
      );
      inHand = const NoKnownKeys();
    }
  }

  bool opens(ReaderAttempt a) =>
      inHand.readerMatch(uid: first.uid, nt: a.nt, nr: a.nr, ar: a.ar) != null;

  var attacked = false;
  var stopped = false;
  ({Object error, StackTrace stack})? failure;
  // One attack: a half and the partners it is tried against. A throw costs
  // this sector key: it is left in [failure], and the loop gives up what
  // remains.
  Future<void> crack(ReaderAttempt half, List<ReaderAttempt> partners) async {
    attacked = true;
    final PairResult result;
    try {
      result = await recoverer.pairKey(first.uid, half, partners);
    } catch (e, st) {
      failure = (error: e, stack: st);
      return;
    }
    if (result.key case final key?) {
      add(key);
    } else if (result.ambiguous) {
      // More than one key fits a pair, so none was reported - see
      // `unique_key` in mfkey32_bridge.c. Not a failure, and to the user the
      // same as no key: more attempts are what settles it either way. Kept so
      // a report of a key the reader surely used, and that never came, can
      // be told apart from one the attempts did not hold. The nonce says
      // which attempt, and keeps two such log lines in a row from folding
      // into one.
      final nt = half.nt.toRadixString(16).padLeft(8, '0');
      LogService.caught(
        '[$logTag] mfkey32 on ${first.sectorName}/${first.keyName}: more '
        'than one key fits reader attempt nt=$nt and a partner, so none was '
        'reported',
      );
    }
  }

  try {
    // Every half, in the order the reader made them: two to a line.
    final halves = [
      for (final n in group) ...[n.attempt0, n.attempt1],
    ];

    // Whether the dictionaries hold the key of [half], reporting it if so.
    bool known(ReaderAttempt half) {
      final key = dictionaries.readerMatch(
        uid: first.uid,
        nt: half.nt,
        nr: half.nr,
        ar: half.ar,
      );
      if (key == null) return false;
      add(key);
      return true;
    }

    // What the dictionaries said of each half, asked once and only when the
    // half is about to be cracked or tried as a partner. A scan is
    // milliseconds on this isolate: asked of every half up front, a reader
    // that used one new key on a hundred lines froze the page for two
    // hundred of them before its one crack.
    final inDictionary = List<bool?>.filled(halves.length, null);

    // Whether the half at [at] is still worth an attack: no key in hand
    // opens it, and the dictionaries hold none that does. So a half the
    // dictionary opens is never somebody's partner: a half it could crack
    // with shares its key, which the dictionary then opens too.
    bool loose(int at) =>
        !opens(halves[at]) && !(inDictionary[at] ??= known(halves[at]));

    // Each unopened half is cracked at most once, against the unopened halves
    // in reach after it, nearest first; with none, it is not cracked at all.
    // A line's first half meets its own line's other half first, so a line
    // made with one key cracks on the first partner tried. A reader cycling
    // through its keys leaves every line of the sector holding halves of two
    // keys, and the halves that share a key then sit on different lines.
    //
    // Only against the next few. A reader that cycles repeats a key after as
    // many attempts as it has keys, so a short reach is enough - and every
    // pair tried carries a small chance of a false key, so a long one
    // would add that chance for halves that, used once, no pair can open.
    //
    // One crack per half, however many partners it has: recovering a half's
    // candidate keys is done once, and each partner then costs less than a
    // tenth of that. Its partners are chosen up front, in the order the pairs
    // would be tried one at a time - what can rule one out is a key found,
    // and a key found ends this half's pairing.
    //
    // Line by line, because a line is the unit the progress counts: one is
    // finished once its halves have been cracked or passed over.
    lines:
    for (var i = 0; i < group.length; i++) {
      for (var at = 2 * i; at < 2 * i + 2; at++) {
        if (!loose(at)) continue;
        final partners = [
          for (
            var p = at + 1;
            p < halves.length && p - at <= readerPairReach;
            p++
          )
            if (loose(p)) halves[p],
        ];
        if (partners.isEmpty) continue;
        if (shouldStop?.call() ?? false) {
          stopped = true;
          break lines;
        }
        await crack(halves[at], partners);
        if (failure != null) {
          // This line and the rest are given up: an engine that failed on
          // one would only fail again on each, and log it every time.
          onLines?.call(group.length - i);
          break lines;
        }
      }
      onLines?.call(1);
    }
  } finally {
    inHand.dispose();
  }
  return ReaderRecovery._(
    keys: List.unmodifiable(found),
    attacked: attacked,
    stopped: stopped,
    failure: failure,
  );
}

/// How many attempts later a half is still tried against an unopened one.
///
/// A reader that cycles through up to this many keys repeats each within
/// reach. Beyond it, a sector key with many unopened halves - a reader trying
/// a list of keys once each, which nothing can recover - would have every
/// pair tried, each a small chance of a false key.
const readerPairReach = 8;
