// A capture followed as it happens. Asked for it before the dump loads, the
// NFC app sends each reader auth over RPC DataExchange as the reader makes it:
// `Sec 0 key A failed nt .. nr .. ar ..`, `Sec 0 key A ok`, or
// `Sec 0 key A nested_failed`, a batch of lines at a time.
//
// The keys a failed try was made with are cracked as the tries come, so the
// user sees what the reader has given up so far, and the capture knows when
// it has all of it: every failed try opened by a key recovered, which takes
// the reader trying each of its keys twice. What the round's keys are is
// still worked out from the log the app writes at the stop: the live lines are
// for following the capture, and a line the app's queue dropped is missing
// here only.
import '../../../services/logging.dart';
import 'known_key_filter.dart';
import 'mfc_dump.dart';
import 'mfkey32_models.dart';
import 'mfkey32_recoverer.dart';
import 'reader_key_recovery.dart' show readerPairReach;

/// What the NFC app is sent, before the dump loads, to send each reader auth
/// as it happens. It implies the emulation log. Firmware that does not know
/// it refuses it.
const emulationLiveRequest = 'mfc_emulation_live';

/// One auth the reader made: [accepted] when the card held the reader's key,
/// and the try mfkey32 cracks when it failed. One that opened, or a nested
/// one, has none.
typedef LiveAuth = ({ReaderSlot slot, bool accepted, ReaderAttempt? attempt});

/// The auths in a batch of lines, in order, and the running total a
/// `Dropped` line gives: auths the app's queue had no room for. A line of a shape this does
/// not know is skipped.
({List<LiveAuth> auths, int? dropped}) parseLiveLines(String text) {
  final auths = <LiveAuth>[];
  int? dropped;
  for (final raw in text.split('\n')) {
    final line = raw.trim();
    if (_dropped.firstMatch(line) case final match?) {
      dropped = int.parse(match[1]!);
    } else if (_parseLine(line) case final auth?) {
      auths.add(auth);
    }
  }
  return (auths: auths, dropped: dropped);
}

final _dropped = RegExp(r'^Dropped (\d+)$');

final _line = RegExp(
  r'^Sec (\d{1,3}) key ([AB]) (ok|failed|nested_failed)'
  r'(?: nt ([0-9a-f]{8}) nr ([0-9a-f]{8}) ar ([0-9a-f]{8}))?$',
);

LiveAuth? _parseLine(String line) {
  final match = _line.firstMatch(line);
  if (match == null) return null;
  // A failed auth always carries its try, and nothing else does.
  if ((match[3] == 'failed') != (match[4] != null)) return null;
  int hex(int group) => int.parse(match[group]!, radix: 16);
  return (
    slot: (int.parse(match[1]!), MfcKeyType.ofLetter(match[2]!)!),
    accepted: match[3] == 'ok',
    attempt: match[4] == null ? null : (nt: hex(4), nr: hex(5), ar: hex(6)),
  );
}

/// The reader's tries so far, by sector key, and the keys recovered from them.
///
/// A try is paired with those taken before it, so [take] is not called again
/// before the last call's future completes.
class LiveCapture {
  LiveCapture({
    required this.cuid,
    required this._recoverer,
    required this._filterOver,
  });

  /// The card's UID as its auths are made with it.
  final int cuid;
  final MfKey32Recoverer _recoverer;
  final KnownKeyFilter Function(Iterable<String> keys) _filterOver;

  final _tries = <ReaderSlot, int>{};
  final _cracking = <ReaderSlot>{};
  final _keys = <({ReaderSlot slot, String key})>[];

  /// The failed tries of each sector key no key found opens.
  final _loose = <ReaderSlot, List<ReaderAttempt>>{};
  final _found = <BigInt>{};
  KnownKeyFilter _filter = const NoKnownKeys();
  bool _disposed = false;

  /// How many auths the reader made to each sector key, in the order it first
  /// made one.
  Map<ReaderSlot, int> get tries => Map.unmodifiable(_tries);

  /// Each sector key's keys, in the order they first opened one of its tries.
  List<({ReaderSlot slot, String key})> get keys => List.unmodifiable(_keys);

  /// The sector keys the reader failed with: those a key can be found for.
  Set<ReaderSlot> get cracking => Set.unmodifiable(_cracking);

  /// Whether a key is recovered and every failed try is opened by one: the
  /// reader has tried each of its keys twice.
  bool get complete =>
      _keys.isNotEmpty && _loose.values.every((tries) => tries.isEmpty);

  /// Takes [auth]: true when it was news - a sector key not seen before, a
  /// key, or a try no key opens. A reader going round again on keys already
  /// recovered is not.
  Future<bool> take(LiveAuth auth) async {
    if (_disposed) return false;
    final slot = auth.slot;
    final keysBefore = _keys.length;
    final firstSeen = !_tries.containsKey(slot);
    _tries[slot] = (_tries[slot] ?? 0) + 1;
    final attempt = auth.attempt;
    if (attempt != null) _cracking.add(slot);
    if (attempt == null || _opens(slot, attempt)) {
      return firstSeen || _keys.length != keysBefore;
    }
    final loose = _loose.putIfAbsent(slot, () => []);
    // Nearest first, as recoverReaderKeys pairs them.
    final partners = loose.reversed.take(readerPairReach).toList();
    if (partners.isNotEmpty) {
      final result = await _recoverer.pairKey(cuid, attempt, partners);
      // Disposed during the crack: a filter built now would never be.
      if (_disposed) return false;
      if (result.key case final key?) {
        _add(key);
        _note(slot, key);
        // A reader may use one key on more than one sector key.
        for (final MapEntry(key: other, value: tries) in _loose.entries) {
          tries.removeWhere((a) => _opens(other, a));
        }
        return true;
      }
    }
    loose.add(attempt);
    return true;
  }

  /// Whether a key found so far opens [attempt], listing it for [slot] if so.
  bool _opens(ReaderSlot slot, ReaderAttempt attempt) {
    final key = _filter.readerMatch(
      uid: cuid,
      nt: attempt.nt,
      nr: attempt.nr,
      ar: attempt.ar,
    );
    if (key == null) return false;
    _note(slot, key);
    return true;
  }

  void _add(BigInt key) {
    if (!_found.add(key)) return;
    _filter.dispose();
    try {
      _filter = _filterOver(_found.map((k) => formatMifareKey(k.toInt())));
    } catch (e, st) {
      // Without it each try is cracked again: slower, and never complete.
      LogService.warn(
        '[LiveCapture] filter over found keys unavailable: '
        '${LogService.describe(e, st)}',
      );
      _filter = const NoKnownKeys();
    }
  }

  void _note(ReaderSlot slot, BigInt key) {
    final hex = formatMifareKey(key.toInt());
    if (!_keys.any((k) => k.slot == slot && k.key == hex)) {
      _keys.add((slot: slot, key: hex));
    }
  }

  void dispose() {
    _disposed = true;
    _filter.dispose();
  }
}
