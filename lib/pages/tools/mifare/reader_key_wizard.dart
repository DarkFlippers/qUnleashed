// The reader-key wizard: learns the keys a reader uses from the Flipper
// emulating a card at it.
//
// A capture round emulates a blank card, so every auth the reader makes fails,
// and the firmware saves when emulation stops what it saw, asked to: the
// nonces of the failed plain auths, and per sector key how its auths ended,
// in `.mfc_emulation.log`. A reader serving several systems tries one key
// per system on the same sector, and emulation cannot tell which is the card's:
// the reader takes any key the dump holds. So the keys are tested, one
// combination per round, and the user says whether the reader opened.
//
// Every round is read back, a test too: a key that opens one sector may take
// the reader on to another the blank card never reached.
//
// What emulation cannot give: a sector the reader opens only after another,
// inside that sector's session. Its nonce goes out encrypted under the dump's
// key, so a reader with another key answers a nonce nobody can see. Such a
// sector is tested with the keys of the others.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../../services/emulate/service.dart' show EmulateError;
import '../../../services/guarded.dart';
import '../../../services/logging.dart';
import '../../../services/native.dart';
import 'key_nonce_parser.dart';
import 'known_key_filter.dart';
import 'mfc_dump.dart';
import 'mfkey32_models.dart';
import 'mfkey32_recoverer.dart';
import 'reader_auth_log.dart';
import 'reader_key_recovery.dart';
import 'recover_routing.dart';

/// Where the wizard keeps the dump it emulates. Hidden, so the NFC app's
/// browser does not list a card mid-way through being learnt.
const readerKeyWizardFolder = '/ext/nfc/.reader_keys';

/// The most combinations one run goes through: a reader trying that many keys
/// is better captured again, held longer, than tested through.
const readerKeyTestCap = 256;

/// The Flipper as the wizard uses it: files on its SD card, and emulating one.
abstract interface class ReaderKeyDevice {
  /// The file's bytes, or null when there is no such file. Throws on a read
  /// short of the file's size.
  Future<List<int>?> read(String path);

  /// The file's size, or null when there is no such file.
  Future<int?> size(String path);

  /// Writes [text] to [path], making its folder.
  Future<void> write(String path, String text);

  /// Removes [path]. One already gone is not an error.
  Future<void> delete(String path);

  /// Emulates the card in [path]: null once it does, otherwise why not.
  Future<EmulateError?> startEmulation(String path);

  /// Asks the emulation for [pathEmulationLog] when it stops. False when the
  /// firmware does not know how.
  Future<bool> requestEmulationLog();

  /// Stops emulating. True only when the firmware vouches for the files it
  /// wrote: the emulation lasted until now and the Flipper answered the stop.
  Future<bool> stopEmulation();
}

/// How [ReaderKeyWizard.save] went.
enum ReaderKeySave { saved, exists, failed }

enum ReaderKeyWizardError {
  /// Another app is open on the Flipper.
  busy,

  /// The Flipper did not start emulating the dump, for another reason.
  emulate,

  /// Reading or writing the Flipper's SD card failed, or the link under it,
  /// or something else the next try need not meet.
  storage,

  /// The firmware does not save what a reader did for a companion app.
  firmware,

  /// No emulation log after emulating: the firmware could not save it.
  noAuthSummary,

  /// The emulation log was cut short, as on a full SD card.
  authSummaryCutShort,

  /// The emulation log has auth lines, and none this app can read as this
  /// card's.
  authSummaryUnreadable,

  /// The emulation ended before the user's answer, or the Flipper did not
  /// answer the stop: what it saved may be partial, or not this round's.
  stopUnconfirmed,

  /// The card as the reader left it would not parse. It stays on the Flipper
  /// until a new run for this UID starts over from a blank card.
  shadowUnreadable,

  /// This build of the app has no key recovery engine.
  engineUnavailable;

  /// Whether trying again can come out otherwise.
  bool get retryable =>
      this != firmware && this != shadowUnreadable && this != engineUnavailable;
}

/// A sector key, as a reader names it in an auth.
typedef ReaderSlot = (int, MfcKeyType);

/// What the run has learnt of one sector key the reader authenticated to.
class ReaderKeySlot {
  const ReaderKeySlot({
    required this.slot,
    required this.keys,
    this.nestedOnly = false,
    this.crackFailed = false,
  });

  final ReaderSlot slot;
  int get sector => slot.$1;
  MfcKeyType get keyType => slot.$2;

  /// The keys to test for it, in the order tested. Each round's go in last
  /// tried first: a reader trying one key per system in turn was seen to end
  /// on the card's own.
  final List<String> keys;

  /// Reached only inside another sector's session, so no key of its own can
  /// be recovered: [keys] are any the reader wrote to it, then those of the
  /// other sector keys.
  final bool nestedOnly;

  /// An attack on its nonces threw, so they may hold a key [keys] lacks.
  final bool crackFailed;
}

/// One combination under test: the key the dump holds for each sector key
/// that has keys to try.
class ReaderKeyTest {
  const ReaderKeyTest(this.number, this.keys);

  /// Counted from 1 over the run.
  final int number;
  final Map<ReaderSlot, String> keys;
}

/// Why a run has nothing more to test.
enum ReaderKeyStuck {
  /// No reader authenticated to the blank card.
  noReader,

  /// The reader authenticated, and no key came of it: one has to be tried
  /// twice to be recovered.
  noKeys,

  /// Every combination of the keys found was tested, and none opened.
  allTested,
}

sealed class ReaderKeyWizardState {
  const ReaderKeyWizardState();
}

/// Nothing started yet.
class WizardIdle extends ReaderKeyWizardState {
  const WizardIdle();
}

/// Talking to the Flipper or cracking: nothing to do but wait.
class WizardBusy extends ReaderKeyWizardState {
  const WizardBusy({this.finishing = false});

  /// Reading a round back and cracking it, rather than getting one ready.
  final bool finishing;
}

/// Emulating a blank card: hold it to the reader until it gives up.
class WizardCapturing extends ReaderKeyWizardState {
  const WizardCapturing();
}

/// Emulating [test]: hold it to the reader, then say whether it opened.
class WizardTesting extends ReaderKeyWizardState {
  const WizardTesting(this.test, {this.readerMissed = false});

  final ReaderKeyTest test;

  /// This test ran before, and the reader made no auth to it.
  final bool readerMissed;
}

/// The reader opened with [test]'s keys, which the dump holds to be saved.
class WizardOpened extends ReaderKeyWizardState {
  const WizardOpened(this.test);
  final ReaderKeyTest test;
}

class WizardStuck extends ReaderKeyWizardState {
  const WizardStuck(this.why);
  final ReaderKeyStuck why;
}

class WizardFailed extends ReaderKeyWizardState {
  const WizardFailed(this.error);
  final ReaderKeyWizardError error;
}

/// A shadow file that would not parse, apart from any other format error.
class _ShadowUnreadable implements Exception {
  const _ShadowUnreadable(this.cause);
  final FormatException cause;

  @override
  String toString() => 'shadow unreadable: $cause';
}

class ReaderKeyWizard extends ChangeNotifier {
  ReaderKeyWizard({
    required this._device,
    required List<int> uid,
    MfcType type = MfcType.classic1k,
    MfKey32Recoverer? recoverer,
    KnownKeyFilter Function(Iterable<String> keys)? filterOver,
  }) : _blank = MfcDump.blank(uid: uid, type: type),
       _dump = MfcDump.blank(uid: uid, type: type),
       _recoverer = recoverer ?? NativeMfKey32Recoverer(),
       _filterOver = filterOver ?? nativeKnownKeyFilter;

  final ReaderKeyDevice _device;
  final MfKey32Recoverer _recoverer;
  final KnownKeyFilter Function(Iterable<String> keys) _filterOver;
  final MfcDump _blank;

  MfcDump _dump;
  ReaderKeyWizardState _state = const WizardIdle();
  bool _disposed = false;

  /// The Flipper may hold a shadow of this run that [_dump] lacks: set once
  /// it emulates, cleared once a round is read back or the shadow deleted.
  /// A shadow from before this wizard is an earlier run's, which this one
  /// starts over from.
  bool _shadowUnread = false;

  /// The Flipper vouched for a round's files and reading them failed, so a
  /// retry reads them again rather than emulating anew.
  bool _readPending = false;

  /// What this round emulates: null for a capture.
  ReaderKeyTest? _test;

  /// The user said the reader opened to [_test]: once read back, the run
  /// stops there.
  bool _opened = false;

  /// The reader made no auth to the last round: a test runs again, and a
  /// capture is said to have met no reader.
  bool _missed = false;

  /// Keys put in since the dump was last uploaded, laid over a shadow read
  /// back at the next start.
  final _pendingKeys = <(int, MfcKeyType, String)>[];

  /// Every sector key the reader authenticated to, in the order first seen.
  final _seen = <ReaderSlot>{};

  /// Those it made a plain auth to that failed: its own nonces can say its key.
  final _plainFailed = <ReaderSlot>{};

  /// Those it reached inside another's session with a key the dump lacked.
  final _nestedFailed = <ReaderSlot>{};

  final _keys = <ReaderSlot, List<String>>{};
  final _crackFailed = <ReaderSlot>{};

  /// One entry per round the reader authenticated in: the key the dump held
  /// for each sector key it authenticated to. A combination agreeing with
  /// one on all of those would meet the same reader, so it is not tested.
  final _rounds = <Map<ReaderSlot, String?>>[];

  int _tests = 0;

  MfcDump get dump => _dump;

  /// Combinations emulated so far.
  int get testsRun => _tests;
  ReaderKeyWizardState get state => _state;

  /// What the run has learnt, by sector, key A before B.
  List<ReaderKeySlot> get slots {
    final sorted = [..._seen]..sort(_bySlot);
    return [
      for (final slot in sorted)
        ReaderKeySlot(
          slot: slot,
          keys: List.unmodifiable(_keysOf(slot, sorted)),
          nestedOnly: _nestedOnly(slot),
          crackFailed: _crackFailed.contains(slot),
        ),
    ];
  }

  bool _nestedOnly(ReaderSlot slot) =>
      _nestedFailed.contains(slot) && !_plainFailed.contains(slot);

  Iterable<String> _keysOf(ReaderSlot slot, List<ReaderSlot> sorted) =>
      _nestedOnly(slot)
      ? {...?_keys[slot], for (final other in sorted) ...?_keys[other]}
      : _keys[slot] ?? const [];

  bool get _roundRunning =>
      _state is WizardBusy ||
      _state is WizardCapturing ||
      _state is WizardTesting;

  String get _base => '$readerKeyWizardFolder/${_dump.uidHex}';

  String get dumpPath => '$_base.nfc';

  /// Where the firmware saves the card once the reader has written to it,
  /// and what it then loads in place of [dumpPath].
  String get _shadowPath => '$_base.shd';

  /// Emulates a blank card, so that every key the reader tries is recovered.
  /// What earlier rounds found stays.
  Future<void> startCapture() async {
    if (_roundRunning) return;
    _dump = _blank;
    // Written over by the blank card, which the start then deletes it for.
    _shadowUnread = false;
    _pendingKeys.clear();
    _test = null;
    _opened = false;
    await _startRound();
  }

  /// The reader is done with the blank card.
  Future<void> finishCapture() async {
    if (_state is! WizardCapturing) return;
    await _finish();
  }

  /// Whether the reader opened to the test being emulated.
  Future<void> answer({required bool opened}) async {
    if (_state is! WizardTesting) return;
    _opened = opened;
    await _finish();
  }

  /// Goes on past a test that opened, to the next combination.
  Future<void> keepTesting() async {
    if (_state is! WizardOpened) return;
    _missed = false;
    await _next();
  }

  /// Tries again what failed: reading a round back when the Flipper vouched
  /// for its files, otherwise the round.
  Future<void> retry() async {
    if (_state is! WizardFailed) return;
    if (!_readPending) return _startRound();
    _emit(const WizardBusy(finishing: true));
    await _readRound();
  }

  /// Uploads the dump and emulates it.
  Future<void> _startRound() async {
    _readPending = false;
    _emit(const WizardBusy());
    try {
      if (_shadowUnread) {
        // What the reader wrote in a round that was not read back.
        final shadow = await _device.read(_shadowPath);
        if (shadow != null) {
          var dump = _parseShadow(shadow);
          for (final (sector, keyType, key) in _pendingKeys) {
            dump = dump.withKey(sector, keyType, key);
          }
          _dump = dump;
        }
      }
      await _device.write(dumpPath, _dump.render());
      // Loaded in place of the dump, so it goes once the dump holds it.
      await _device.delete(_shadowPath);
      _shadowUnread = false;
      _pendingKeys.clear();
      // Left from an earlier emulation, it would pass for this round's.
      await _device.delete(pathEmulationLog);
    } on _ShadowUnreadable catch (e, st) {
      return _fail(ReaderKeyWizardError.shadowUnreadable, 'shadow', e, st);
    } catch (e, st) {
      return _fail(ReaderKeyWizardError.storage, 'prepare', e, st);
    }
    if (_disposed) return;
    final EmulateError? refused;
    var logged = false;
    try {
      refused = await _device.startEmulation(dumpPath);
      if (refused == null) {
        _shadowUnread = true;
        // Firmware that saves nothing for the round says so now, before the
        // user holds the Flipper to the reader for nothing.
        logged = await _device.requestEmulationLog();
      }
    } catch (e, st) {
      if (_shadowUnread) await _stopUnread();
      return _fail(ReaderKeyWizardError.emulate, 'start', e, st);
    }
    if (_disposed || (refused == null && !logged)) {
      // The reader would go on talking to an emulation nobody stops.
      if (refused == null) await _stopUnread();
      if (!logged) LogService.warn('[ReaderKeyWizard] emulation log refused');
      return _emit(const WizardFailed(ReaderKeyWizardError.firmware));
    }
    _emit(switch ((refused, _test)) {
      (null, null) => const WizardCapturing(),
      (null, final test?) => WizardTesting(test, readerMissed: _missed),
      (EmulateError.busy, _) => const WizardFailed(ReaderKeyWizardError.busy),
      _ => const WizardFailed(ReaderKeyWizardError.emulate),
    });
  }

  /// Stops an emulation no round will be read back from.
  Future<void> _stopUnread() =>
      guarded('[ReaderKeyWizard] stop unread', _device.stopEmulation);

  /// Stops emulating and works out what the reader did.
  Future<void> _finish() async {
    _emit(const WizardBusy(finishing: true));
    final bool vouched;
    try {
      vouched = await _device.stopEmulation();
    } catch (e, st) {
      return _fail(ReaderKeyWizardError.stopUnconfirmed, 'stop', e, st);
    }
    if (!vouched) {
      LogService.warn(
        '[ReaderKeyWizard] the emulation ended before the answer, or its stop '
        'went unanswered',
      );
      return _emit(const WizardFailed(ReaderKeyWizardError.stopUnconfirmed));
    }
    _readPending = true;
    await _readRound();
  }

  Future<void> _readRound() async {
    final bool read;
    try {
      read = await _readBack();
    } on _ShadowUnreadable catch (e, st) {
      return _fail(ReaderKeyWizardError.shadowUnreadable, 'shadow', e, st);
    } on NativeEngineUnavailable catch (e, st) {
      // A build without the engine: no user of it can recover a key.
      return _fail(
        ReaderKeyWizardError.engineUnavailable,
        'mfkey32',
        e,
        st,
        alert: true,
      );
    } catch (e, st) {
      return _fail(ReaderKeyWizardError.storage, 'read back', e, st);
    }
    if (!read || _disposed) return;
    if (_opened) return _emit(WizardOpened(_test!));
    await _next();
  }

  /// Reads the round back into what the run knows. False when it emitted why
  /// it could not.
  Future<bool> _readBack() async {
    final shadow = await _device.read(_shadowPath);
    final bytes = await _device.read(pathEmulationLog);
    // All read: what fails from here on, reading again would not mend.
    _readPending = false;
    final written = shadow == null ? null : _parseShadow(shadow);

    if (bytes == null) {
      LogService.warn('[ReaderKeyWizard] no emulation log after the stop');
      _emit(const WizardFailed(ReaderKeyWizardError.noAuthSummary));
      return false;
    }
    final log = utf8.decode(bytes, allowMalformed: true);
    final parsed = parseReaderAuthLog(log, cuid: _dump.cuid);
    if (parsed == null) {
      LogService.warn('[ReaderKeyWizard] the emulation log has no End');
      _emit(const WizardFailed(ReaderKeyWizardError.authSummaryCutShort));
      return false;
    }
    if (parsed.skipped > 0) {
      LogService.warn(
        '[ReaderKeyWizard] ${parsed.skipped} emulation log lines not for this '
        'card or not understood',
      );
      // The reader did authenticate: "no reader came" would send the user
      // back to it for nothing.
      if (parsed.auths.isEmpty) {
        _emit(const WizardFailed(ReaderKeyWizardError.authSummaryUnreadable));
        return false;
      }
    }

    final nonces = KeyNonceParser.parse(log)
        .where((n) => n.uid == _dump.cuid)
        .toList();
    final crackFailed = await _crack(nonces);
    if (_disposed) return false;

    // A sector past the card's has no key to hold.
    final auths = [
      for (final auth in parsed.auths)
        if (auth.sector < _dump.type.sectors) auth,
    ];
    final round = {
      for (final auth in auths)
        (auth.sector, auth.keyType): _dump.keyOf(auth.sector, auth.keyType),
    };
    if (round.isNotEmpty) _rounds.add(round);
    _missed = round.isEmpty;
    for (final auth in auths) {
      final slot = (auth.sector, auth.keyType);
      _seen.add(slot);
      if (auth.failed > 0) _plainFailed.add(slot);
      if (auth.nestedFailed > 0) _nestedFailed.add(slot);
    }
    _crackFailed.addAll(crackFailed);
    if (written != null) {
      // A key the reader wrote is one it chose: tested first.
      for (var sector = 0; sector < written.type.sectors; sector++) {
        for (final keyType in MfcKeyType.values) {
          final key = written.keyOf(sector, keyType);
          if (key == null || key == _dump.keyOf(sector, keyType)) continue;
          final keys = _keys.putIfAbsent((sector, keyType), () => []);
          if (!keys.contains(key)) keys.insert(0, key);
        }
      }
      _dump = written;
    }
    _shadowUnread = false;
    return true;
  }

  /// Emulates the next combination not yet met, the same one again when the
  /// reader made no auth to it, or says why there is none.
  Future<void> _next() async {
    final test = _missed ? _test : _nextTest();
    if (test == null) {
      return _emit(
        WizardStuck(
          _missed
              ? ReaderKeyStuck.noReader
              : slots.any((s) => s.keys.isNotEmpty)
              ? ReaderKeyStuck.allTested
              : ReaderKeyStuck.noKeys,
        ),
      );
    }
    _test = test;
    for (final MapEntry(key: (sector, keyType), value: key)
        in test.keys.entries) {
      _dump = _dump.withKey(sector, keyType, key);
      _pendingKeys.add((sector, keyType, key));
    }
    await _startRound();
  }

  ReaderKeyTest? _nextTest() {
    final dims = [
      for (final slot in slots)
        if (slot.keys.isNotEmpty) slot,
    ];
    if (dims.isEmpty) return null;
    final at = List.filled(dims.length, 0);
    for (var n = 0; n < readerKeyTestCap; n++) {
      final keys = {
        for (var i = 0; i < dims.length; i++) dims[i].slot: dims[i].keys[at[i]],
      };
      if (!_met(keys)) return ReaderKeyTest(++_tests, keys);
      // The last sector key turns fastest.
      var i = dims.length - 1;
      while (i >= 0 && ++at[i] == dims[i].keys.length) {
        at[i] = 0;
        i--;
      }
      if (i < 0) return null;
    }
    return null;
  }

  bool _met(Map<ReaderSlot, String> keys) => _rounds.any(
    (round) => round.entries.every(
      (e) => (keys[e.key] ?? _dump.keyOf(e.key.$1, e.key.$2)) == e.value,
    ),
  );

  /// Writes the dump to [path], a `.nfc`, unless a file is there or a shadow
  /// beside it, which the Flipper would load in its place.
  Future<ReaderKeySave> save(String path) async {
    final shadow = '${path.substring(0, path.length - '.nfc'.length)}.shd';
    try {
      if (await _device.size(path) != null ||
          await _device.size(shadow) != null) {
        return ReaderKeySave.exists;
      }
      await _device.write(path, _dump.render());
      return ReaderKeySave.saved;
    } catch (e, st) {
      LogService.warn(
        '[ReaderKeyWizard] save to $path failed: ${LogService.describe(e, st)}',
      );
      return ReaderKeySave.failed;
    }
  }

  static MfcDump _parseShadow(List<int> bytes) {
    try {
      return MfcDump.parse(utf8.decode(bytes));
    } on FormatException catch (e) {
      throw _ShadowUnreadable(e);
    }
  }

  /// Cracks this round's nonces into [_keys]. Returns the sector keys whose
  /// attack threw; throws [NativeEngineUnavailable] when there is no engine
  /// to attack with, which no later round will have either.
  Future<Set<ReaderSlot>> _crack(List<MfKey32Nonce> nonces) async {
    final failed = <ReaderSlot>{};
    for (final group in groupReaderNonces(nonces)) {
      final sector = int.tryParse(group.first.sectorName);
      final keyType = MfcKeyType.ofLetter(group.first.keyName);
      if (sector == null || keyType == null) continue;
      final slot = (sector, keyType);
      final recovery = await recoverReaderKeys(
        group,
        recoverer: _recoverer,
        filterOver: _filterOver,
        shouldStop: () => _disposed,
        logTag: 'ReaderKeyWizard',
      );
      if (recovery.failure case (:final error, :final stack)) {
        if (error is NativeEngineUnavailable) {
          Error.throwWithStackTrace(error, stack);
        }
        failed.add(slot);
        LogService.error(
          '[ReaderKeyWizard] mfkey32 failed on ${slot.$1}/${slot.$2.name}: '
          '${LogService.describe(error, stack)}',
        );
      }
      // Found in the order the reader tried them, no dictionary being asked;
      // the last tried goes first.
      final known = _keys.putIfAbsent(slot, () => []);
      for (final key in recovery.keys.reversed) {
        final hex = formatMifareKey(key.toInt());
        if (!known.contains(hex)) known.add(hex);
      }
      if (_disposed) break;
    }
    return failed;
  }

  void _fail(
    ReaderKeyWizardError error,
    String what,
    Object e,
    StackTrace st, {
    bool alert = false,
  }) {
    final line =
        '[ReaderKeyWizard] $what failed: ${LogService.describe(e, st)}';
    alert ? LogService.error(line) : LogService.warn(line);
    _emit(WizardFailed(error));
  }

  void _emit(ReaderKeyWizardState state) {
    if (_disposed) return;
    _state = state;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    // Left emulating, the Flipper would answer the reader until someone
    // closed the NFC app by hand. A start still under way stops itself.
    if (_state is WizardCapturing || _state is WizardTesting) {
      unawaited(
        guarded('[ReaderKeyWizard] stop on dispose', _device.stopEmulation),
      );
    }
    super.dispose();
  }
}

int _bySlot(ReaderSlot a, ReaderSlot b) =>
    a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.index.compareTo(b.$2.index);
