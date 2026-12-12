// The reader-key wizard: learns the keys a reader uses from the Flipper
// emulating a card at it.
//
// A capture round emulates a blank card, so the keys the reader tries fail,
// and the firmware, asked to, saves what it saw when emulation stops: the
// nonces of the failed plain auths, and per sector key how its auths ended,
// in `.mfc_emulation.log`. A reader serving several systems tries one key
// per system on the same sector, and emulation cannot tell which is the card's:
// the reader takes any key the dump holds. So the keys are tested, one
// combination per round, and the user says whether the reader opened. The
// card may hold none of them for a sector: testing deeper, once every
// combination of the keys found was tested and none opened, the tests leave
// sectors blank too.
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
import 'known_key_filter.dart';
import 'live_capture.dart';
import 'mfc_dump.dart';
import 'mfkey32_models.dart';
import 'mfkey32_recoverer.dart';
import 'reader_auth_log.dart';
import 'reader_key_recovery.dart';
import 'recover_routing.dart';

/// Where the wizard keeps the dump it emulates. Hidden, so the NFC app's
/// browser does not list a card mid-way through being learnt.
const readerKeyWizardFolder = '/ext/nfc/.reader_keys';

/// The most tests one run makes: past that many, tapping through the rest is
/// no way to learn a reader.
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

  /// Moves [from] to [to], over any file there; on the Flipper itself, a case
  /// alone changed included.
  Future<void> rename(String from, String to);

  /// Emulates the card in [path]: null once it does, otherwise why not.
  ///
  /// With [onLive], the firmware is first asked to send the reader's auths as
  /// they happen: each batch of lines goes to [onLive] until the emulation
  /// stops, and [isLive] says whether it agreed. [onEnded] is called once if
  /// the emulation ends before [stopEmulation]: closed on the Flipper, or
  /// with the link.
  Future<EmulateError?> startEmulation(
    String path, {
    void Function(String lines)? onLive,
    void Function(EmulationEnd how)? onEnded,
  });

  /// Whether the emulation running sends the reader's auths as they happen.
  bool get isLive;

  /// Asks the emulation for [pathEmulationLog] when it stops. False when the
  /// firmware does not know how.
  Future<bool> requestEmulationLog();

  /// Stops emulating. True only when the firmware vouches for the files it
  /// wrote: the Flipper answered the stop, or the app closed there of itself
  /// once it had saved them.
  Future<bool> stopEmulation();
}

/// How an emulation ended before the wizard stopped it.
enum EmulationEnd {
  /// The app closed there, as on Back, once it had saved the round's files.
  closed,

  /// The link went, and the app with it, or another Flipper took its place.
  linkLost,
}

/// How [ReaderKeyWizard.save] went.
enum ReaderKeySave { saved, exists, failed }

enum ReaderKeyWizardError {
  /// Another app is open on the Flipper.
  busy,

  /// The Flipper did not start emulating the dump, for another reason, or
  /// the link failed as it started.
  emulate,

  /// Reading or writing the Flipper's SD card failed, or the link under it,
  /// or something else the next try need not meet.
  storage,

  /// The firmware does not save what a reader did for a companion app.
  firmware,

  /// No emulation log after emulating: the firmware could not save it.
  noEmulationLog,

  /// The emulation log was cut short, as on a full SD card.
  emulationLogCutShort,

  /// The emulation log has auth lines, and none this app can read as this
  /// card's.
  emulationLogUnreadable,

  /// The emulation ended before the wizard stopped it, or the Flipper did not
  /// answer the stop: what it saved may be partial, or not this round's.
  stopUnconfirmed,

  /// The link to the Flipper went during a round, and the emulation with it.
  linkLost,

  /// The card as the reader left it would not parse. It stays on the Flipper
  /// until a new run for this UID starts over from a blank card.
  shadowUnreadable,

  /// This build of the app has no key recovery engine.
  engineUnavailable;

  /// Whether trying again can come out otherwise.
  bool get retryable =>
      this != firmware && this != shadowUnreadable && this != engineUnavailable;
}

/// What the tests combine for one sector key the reader authenticated to.
class ReaderKeySlot {
  const ReaderKeySlot({
    required this.slot,
    required this.keys,
    required this.candidates,
    required this.nestedOnly,
    required this.crackFailed,
  });

  final ReaderSlot slot;
  int get sector => slot.$1;
  MfcKeyType get keyType => slot.$2;

  /// The keys to test for it, in the order tested: any the reader wrote to
  /// it, then each round's in reverse of the order the reader first tried
  /// them, the captures' alone unless [ReaderKeyWizard.deeper], since a
  /// reader trying one key per system in turn was seen to end on the card's
  /// own.
  final List<String> keys;

  /// [keys], then, testing deeper and until a test opens, the blank card's
  /// key, tried only once every combination of [keys] was.
  final List<String> candidates;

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
  ReaderKeyTest(this.number, Map<ReaderSlot, String> keys)
    : keys = Map.unmodifiable(keys);

  /// Counted from 1 over the run.
  final int number;
  final Map<ReaderSlot, String> keys;
}

/// What the reader made of the key a test gave a sector key.
enum ReaderKeyVerdict {
  /// It authenticated with it: the reader's key there.
  accepted,

  /// It tried it and failed: the reader holds another key there.
  refused,
}

/// What a round showed of one sector key the reader reached: the key the
/// card held there, and what the reader made of it.
typedef ReaderKeyReached = ({String? key, ReaderKeyVerdict verdict});

/// A test the user answered, and every sector key the reader reached in it,
/// in the test's or not.
typedef ReaderKeyTested = ({
  ReaderKeyTest test,
  bool opened,
  Map<ReaderSlot, ReaderKeyReached> reached,
});

/// What the user made of a test round.
enum _Answer { opened, shut, again, stop }

/// Why a run has nothing more to test.
enum ReaderKeyStuck {
  /// No reader authenticated to the blank card.
  noReader,

  /// The reader authenticated, and no key came of it: one has to be tried
  /// twice to be recovered.
  noKeys,

  /// Every combination of the keys found was tested, and none opened.
  allTested,

  /// [readerKeyTestCap] tests ran, none opened, and more combinations are left.
  tooMany,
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
  const WizardCapturing({this.live, this.elapsed = Duration.zero});

  /// What the reader has done so far; null on firmware that does not send
  /// auths live, or once following them failed.
  final LiveCaptureView? live;

  /// How long the Flipper has been the blank card, in whole seconds.
  final Duration elapsed;
}

/// A capture read back with keys in it: the tests start when the user says.
class WizardCaptured extends ReaderKeyWizardState {
  const WizardCaptured({
    required this.elapsed,
    this.live,
    required this.byItself,
  });

  /// How long the capture ran.
  final Duration elapsed;

  /// The capture as it ended, on firmware that said as it went.
  final LiveCaptureView? live;

  /// It stopped once nothing new came for [ReaderKeyWizard.liveSettle],
  /// rather than at the user's word.
  final bool byItself;
}

/// A capture as it goes.
class LiveCaptureView {
  const LiveCaptureView({
    required this.tries,
    required this.keys,
    required this.complete,
    required this.quiet,
    this.cracking = const {},
    this.readerAfter,
  });

  /// How many auths the reader made to each sector key, in the order it
  /// first made one.
  final Map<ReaderSlot, int> tries;

  /// The sector keys of [tries] the reader failed with, whose keys a crack
  /// can give: one it opened with the blank key, or reached only nested,
  /// has none to find.
  final Set<ReaderSlot> cracking;

  /// Each sector key's keys, in the order they first opened one of its tries.
  final List<({ReaderSlot slot, String key})> keys;

  /// The sector keys [keys] has a key for.
  Set<ReaderSlot> get found => {for (final (:slot, key: _) in keys) slot};

  /// Every key the reader tried is recovered: the capture stops once nothing
  /// new comes for [ReaderKeyWizard.liveSettle].
  final bool complete;

  /// No auth yet, [ReaderKeyWizard.readerQuietAfter] into the capture.
  final bool quiet;

  /// How far into the capture the reader made its first auth; null before.
  final Duration? readerAfter;
}

/// Emulating [test]: hold it to the reader, then say whether it opened.
class WizardTesting extends ReaderKeyWizardState {
  const WizardTesting(
    this.test, {
    this.readerMissed = false,
    this.endedOnFlipper = false,
    this.verdicts,
    this.next,
  });

  final ReaderKeyTest test;

  /// This test ran before, and the reader made no auth to it.
  final bool readerMissed;

  /// The emulation ended on the Flipper, Back pressed there: only the answer
  /// is left.
  final bool endedOnFlipper;

  /// What the reader made of each sector key it has authenticated to so far,
  /// on firmware that says as it happens; null elsewhere.
  final Map<ReaderSlot, ReaderKeyVerdict>? verdicts;

  /// The keys of the test that follows should this one not open, the reader
  /// getting no further than it has; null when no test follows.
  final Map<ReaderSlot, String>? next;
}

/// The user stopped the tests at [test], unanswered, and none before it
/// opened: going on picks up at its number, with the same keys unless the
/// stopped round showed more.
class WizardStopped extends ReaderKeyWizardState {
  const WizardStopped(this.test);
  final ReaderKeyTest test;
}

/// The reader opened with [test]'s keys, which [dump] holds to be saved.
class WizardOpened extends ReaderKeyWizardState {
  const WizardOpened(this.test, this.dump, {required this.more, this.verdicts});
  final ReaderKeyTest test;
  final MfcDump dump;

  /// What the reader made of [test]'s keys, as followed live.
  final Map<ReaderSlot, ReaderKeyVerdict>? verdicts;

  /// False once the tests after it ran out and none opened: the run is back
  /// at it.
  final bool more;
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
    required MfcIdentity identity,
    MfKey32Recoverer? recoverer,
    KnownKeyFilter Function(Iterable<String> keys)? filterOver,
  }) : _blank = MfcDump.blankOf(identity),
       _dump = MfcDump.blankOf(identity),
       _recoverer = recoverer ?? NativeMfKey32Recoverer(),
       _filterOver = filterOver ?? nativeKnownKeyFilter;

  /// How long a capture holding every key the reader tried waits for anything
  /// new before it stops.
  static const liveSettle = Duration(seconds: 2);

  /// How long a capture waits for the reader's first auth before saying the
  /// reader is quiet.
  static const readerQuietAfter = Duration(seconds: 10);

  final ReaderKeyDevice _device;
  final MfKey32Recoverer _recoverer;
  final KnownKeyFilter Function(Iterable<String> keys) _filterOver;
  final MfcDump _blank;

  MfcDump _dump;
  ReaderKeyWizardState _state = const WizardIdle();
  bool _disposed = false;

  /// The capture under way, followed as it happens.
  LiveCapture? _live;

  /// Lines are taken one batch after another: a crack is awaited.
  Future<void> _liveTaken = Future<void>.value();
  Timer? _settle;

  /// Runs for [readerQuietAfter] from the start of a capture followed live.
  Timer? _quietTimer;

  /// Counts the capture's seconds while it emulates.
  Timer? _clock;
  Duration _elapsed = Duration.zero;
  Duration? _readerAfter;

  /// The last capture as it ended, and whether it ended itself.
  LiveCaptureView? _lastLive;
  bool _byItself = false;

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

  /// What the reader makes of the test round's keys as it happens: null for a
  /// capture, and on firmware that does not say.
  Map<ReaderSlot, ReaderKeyVerdict>? _verdicts;

  /// The last test round's, as it ended.
  Map<ReaderSlot, ReaderKeyVerdict>? _lastVerdicts;

  final _history = <ReaderKeyTested>[];

  /// Where the card each test opened to is saved, by test number.
  final _savedTo = <int, String>{};

  /// What the user made of the round under way; null until they say.
  _Answer? _answer;

  /// The test round's emulation ended on the Flipper before the answer.
  bool _endedThere = false;

  /// How the round's emulation ended while it was still starting: taken once
  /// it is under way.
  EmulationEnd? _endedStarting;

  /// Where the run goes back to, for Save, once the tests after it run out.
  WizardOpened? _lastOpened;

  /// The reader made no auth to the last capture, or none to the keys under
  /// the last test: a test runs again, and a capture is said to have met no
  /// reader.
  bool _missed = false;

  /// What every round found.
  final _found = _Found();

  /// What the captures alone found: what the tests combine unless [deeper].
  final _captured = _Found();

  /// What the round being read back adds to: a test's adds nothing to
  /// [_captured].
  List<_Found> get _finding => [_found, if (_test == null) _captured];

  bool _deeper = false;

  /// What the round being read back showed of each sector key the reader
  /// reached.
  Map<ReaderSlot, ReaderKeyReached> _reached = const {};

  /// Those whose attack threw.
  final _crackFailed = <ReaderSlot>{};

  /// One entry per round the reader authenticated in: the key the dump held
  /// for each sector key it authenticated to. A combination agreeing with
  /// one on all of those would meet the same reader, so it is not tested.
  final _rounds = <Map<ReaderSlot, String?>>[];

  int _tests = 0;

  /// Combinations emulated so far.
  int get testsRun => _tests;

  /// The tests answered, the latest last.
  List<ReaderKeyTested> get history => List.unmodifiable(_history);

  /// Where the card [test] opened to is saved; null before it is.
  String? savedTo(ReaderKeyTest test) => _savedTo[test.number];

  /// The card the wizard emulates, its keys aside.
  MfcIdentity get identity => _blank.identity;

  /// The test under way, or the last one; null for a capture.
  ReaderKeyTest? get test => _test;

  /// What the reader made of the last test round's keys, as it ended.
  Map<ReaderSlot, ReaderKeyVerdict>? get lastVerdicts => _lastVerdicts;

  /// Whether capturing again can lead to another test.
  bool get canCapture => _tests < readerKeyTestCap;
  ReaderKeyWizardState get state => _state;

  /// Whether the tests go past what the captures found: to sector keys the
  /// reader reaches only in a test and the keys it tries there, and while no
  /// test has opened, to the blank card's key. Off, a reader that checks
  /// one sector key per system it knows meets far fewer tests.
  bool get deeper => _deeper;
  set deeper(bool value) {
    if (value == _deeper) return;
    _deeper = value;
    if (!_disposed) notifyListeners();
  }

  /// The tests ran out short of [deeper], and with it on more are left.
  bool get canTestDeeper =>
      !_deeper &&
      _tests < readerKeyTestCap &&
      switch (_state) {
        WizardOpened(more: false, :final test) =>
          _untested(deeper: true, also: test.keys) != null,
        WizardStuck(why: ReaderKeyStuck.allTested) =>
          _untested(deeper: true) != null,
        _ => false,
      };

  /// What the tests combine, by sector, key A before B.
  List<ReaderKeySlot> get slots => _slotsOf(deeper: _deeper);

  List<ReaderKeySlot> _slotsOf({required bool deeper}) {
    final found = deeper ? _found : _captured;
    final blank = deeper && !_history.any((t) => t.opened);
    final sorted = [...found.seen]..sort(compareReaderSlots);
    return [
      for (final slot in sorted) _slotOf(found, slot, sorted, blank: blank),
    ];
  }

  ReaderKeySlot _slotOf(
    _Found found,
    ReaderSlot slot,
    List<ReaderSlot> sorted, {
    required bool blank,
  }) {
    final keys = found.keysOf(slot, sorted).toList();
    return ReaderKeySlot(
      slot: slot,
      keys: List.unmodifiable(keys),
      candidates: List.unmodifiable({
        ...keys,
        if (blank) ?_blank.keyOf(slot.$1, slot.$2),
      }),
      nestedOnly: found.nestedOnly(slot),
      crackFailed: _crackFailed.contains(slot),
    );
  }

  bool get _emulating => _state is WizardCapturing || _state is WizardTesting;

  bool get _roundRunning => _state is WizardBusy || _emulating;

  String get _base => '$readerKeyWizardFolder/${_dump.uidHex}';

  String get dumpPath => '$_base.nfc';

  /// Where the firmware saves the card once the reader has written to it,
  /// and what it then loads in place of [dumpPath].
  String get _shadowPath => _shadowOf(dumpPath);

  /// The shadow the Flipper keeps beside the card at [path], and loads in
  /// its place.
  static String _shadowOf(String path) =>
      '${path.substring(0, path.length - '.nfc'.length)}.shd';

  /// Emulates a blank card, so that every key the reader tries is recovered.
  /// What earlier rounds found stays.
  Future<void> startCapture() async {
    if (_roundRunning || !canCapture) return;
    _dump = _blank;
    // A capture starts from the blank card: the start deletes any shadow.
    _shadowUnread = false;
    _test = null;
    await _startRound();
  }

  /// The reader is done with the blank card.
  Future<void> finishCapture() => _finishCapture(byItself: false);

  Future<void> _finishCapture({required bool byItself}) async {
    if (_state is! WizardCapturing) return;
    _byItself = byItself;
    await _finish();
  }

  /// Tests the keys the capture found.
  Future<void> startTesting() async {
    if (_state is! WizardCaptured) return;
    await _next();
  }

  /// Whether the reader opened to the test being emulated.
  Future<void> answer({required bool opened}) async {
    if (_state is! WizardTesting) return;
    _answer = opened ? _Answer.opened : _Answer.shut;
    await _finish();
  }

  /// Emulates the test under way again from its start, unanswered: the
  /// Flipper missed the reader.
  Future<void> repeatTest() async {
    if (_state is! WizardTesting) return;
    _answer = _Answer.again;
    await _finish();
  }

  /// Stops emulating the test under way, unanswered: the run goes back to
  /// the last test that opened, or waits to go on.
  Future<void> stopTesting() async {
    if (_state is! WizardTesting) return;
    _answer = _Answer.stop;
    await _finish();
  }

  /// Goes on past a test that opened, or where the tests were stopped, to
  /// the next combination.
  Future<void> keepTesting() async {
    switch (_state) {
      case WizardOpened(more: true, :final test):
        // Tested, even had the reader made no auth to it. The state's, not
        // [_test]: back at an earlier test that opened, that is a later one.
        _rounds.add(test.keys);
      case WizardStopped():
        break;
      case _:
        return;
    }
    _missed = false;
    await _next();
  }

  /// Turns [deeper] on where the tests ran out without it, and goes on.
  Future<void> testDeeper() async {
    if (!canTestDeeper) return;
    if (_state case WizardOpened(:final test)) _rounds.add(test.keys);
    _deeper = true;
    _missed = false;
    await _next();
  }

  /// Tries again what failed: reading a round back when the Flipper vouched
  /// for its files, otherwise the round.
  Future<void> retry() async {
    if (_state case WizardFailed(:final error) when error.retryable) {
      if (!_readPending) return _startRound();
      _emit(const WizardBusy(finishing: true));
      await _readRound();
    }
  }

  /// Uploads the dump and emulates it.
  Future<void> _startRound() async {
    _readPending = false;
    _emit(const WizardBusy());
    try {
      if (_shadowUnread) {
        // What the reader wrote in a round that was not read back.
        final shadow = await _device.read(_shadowPath);
        if (shadow != null) _takeWritten(_parseShadow(shadow));
      }
      await _device.write(dumpPath, _dump.render());
      // Loaded in place of the dump, so it goes once the dump holds it.
      await _device.delete(_shadowPath);
      _shadowUnread = false;
      // Left from an earlier emulation, it would pass for this round's.
      await _device.delete(pathEmulationLog);
    } on _ShadowUnreadable catch (e, st) {
      return _fail(ReaderKeyWizardError.shadowUnreadable, 'shadow', e, st);
    } catch (e, st) {
      return _fail(ReaderKeyWizardError.storage, 'prepare', e, st);
    }
    if (_disposed) return;
    // An answer is to the round it was given in.
    _answer = null;
    _endedThere = false;
    _endedStarting = null;
    final capture = _test == null;
    _endLive();
    if (capture) {
      _elapsed = Duration.zero;
      _readerAfter = null;
      // Ahead of the start: the first auths can come as the dump loads.
      _live = LiveCapture(
        cuid: _dump.cuid,
        recoverer: _recoverer,
        filterOver: _filterOver,
      );
      _quietTimer = Timer(readerQuietAfter, _showCapture);
    }
    _verdicts = capture ? null : {};
    final EmulateError? refused;
    try {
      refused = await _device.startEmulation(
        dumpPath,
        onLive: _onLive,
        onEnded: _onEnded,
      );
    } catch (e, st) {
      _endLive();
      return _fail(ReaderKeyWizardError.emulate, 'start', e, st);
    }
    if (refused != null) {
      _endLive();
      return _emit(
        WizardFailed(
          refused == EmulateError.busy
              ? ReaderKeyWizardError.busy
              : ReaderKeyWizardError.emulate,
        ),
      );
    }
    _shadowUnread = true;
    // From here on a failure stops the emulation: the reader would go on
    // talking to it with nobody to stop it.
    final bool logged;
    try {
      // Firmware that saves nothing for the round says so now, before the
      // user holds the Flipper to the reader for nothing.
      logged = await _device.requestEmulationLog();
    } catch (e, st) {
      await _stopUnread();
      return _fail(ReaderKeyWizardError.emulate, 'log request', e, st);
    }
    if (!logged) {
      await _stopUnread();
      LogService.warn('[ReaderKeyWizard] emulation log refused');
      return _emit(const WizardFailed(ReaderKeyWizardError.firmware));
    }
    if (_disposed) return _stopUnread();
    // Nothing to follow: the user ends the round.
    if (!_device.isLive) {
      _endLive();
      _verdicts = null;
    }
    if (_test != null) {
      _emit(_testing());
    } else {
      _clock = Timer.periodic(const Duration(seconds: 1), (_) {
        _elapsed += const Duration(seconds: 1);
        _showCapture();
      });
      _emit(_capturing());
    }
    if (_endedStarting case final how?) {
      _endedStarting = null;
      _onEnded(how);
    }
  }

  WizardTesting _testing() => WizardTesting(
    _test!,
    readerMissed: _missed,
    endedOnFlipper: _endedThere,
    verdicts: _verdictsSoFar,
    next: _nextIfShut(),
  );

  Map<ReaderSlot, ReaderKeyVerdict>? get _verdictsSoFar => switch (_verdicts) {
    final verdicts? => Map.unmodifiable(verdicts),
    null => null,
  };

  WizardCapturing _capturing() =>
      WizardCapturing(live: _liveView(), elapsed: _elapsed);

  LiveCaptureView? _liveView() => switch (_live) {
    final live? => LiveCaptureView(
      tries: live.tries,
      cracking: live.cracking,
      keys: live.keys,
      complete: live.complete,
      quiet: _quietTimer?.isActive == false && live.tries.isEmpty,
      readerAfter: _readerAfter,
    ),
    null => null,
  };

  void _showCapture() {
    if (_state is WizardCapturing) _emit(_capturing());
  }

  /// The emulation ended on the Flipper before the wizard stopped it.
  void _onEnded(EmulationEnd how) {
    if (_disposed) return;
    switch ((how, _state)) {
      case (EmulationEnd.closed, WizardCapturing()):
        // Back there is Done here: the Flipper saved the round as it closed.
        unawaited(
          guarded(
            '[ReaderKeyWizard] closed on the Flipper',
            () => _finishCapture(byItself: false),
          ),
        );
      case (EmulationEnd.closed, WizardTesting()):
        // Only the user knows whether the reader opened.
        _endedThere = true;
        _emit(_testing());
      case (EmulationEnd.linkLost, WizardCapturing() || WizardTesting()):
        LogService.warn('[ReaderKeyWizard] the link went during a round');
        _clock?.cancel();
        _endLive();
        // What the Flipper saved as the app closed with the link is not
        // vouched for: the round runs again, the reader's writes merged.
        unawaited(
          guarded(
            '[ReaderKeyWizard] stop after the link',
            _device.stopEmulation,
          ),
        );
        _emit(const WizardFailed(ReaderKeyWizardError.linkLost));
      case (_, WizardBusy(finishing: false)):
        // Ahead of the round's screen, which would cover it.
        _endedStarting = how;
      case _:
        // A round already stopping: its stop finds out.
        return;
    }
  }

  void _onLive(String lines) {
    final (:auths, :dropped) = parseLiveLines(lines);
    if (dropped != null) {
      // Missing from the live view only: the round's log keeps every auth.
      LogService.warn(
        '[ReaderKeyWizard] Flipper dropped $dropped live auths so far',
      );
    }
    if (auths.isEmpty) return;
    if (_verdicts case final verdicts?) {
      var changed = false;
      for (final (:slot, :accepted, attempt: _) in auths) {
        final made = accepted
            ? ReaderKeyVerdict.accepted
            : ReaderKeyVerdict.refused;
        // A reader with more than one key tries them in turn: one is enough.
        final was = verdicts[slot];
        if (was == made || was == ReaderKeyVerdict.accepted) continue;
        verdicts[slot] = made;
        changed = true;
      }
      // A reader going round again changes nothing to show.
      if (changed && _state is WizardTesting) _emit(_testing());
      return;
    }
    final live = _live;
    if (live == null) return;
    _liveTaken = _liveTaken.then(
      (_) => guarded('[ReaderKeyWizard] live', () => _take(live, auths)),
    );
  }

  Future<void> _take(LiveCapture live, List<LiveAuth> auths) async {
    // Before the crack: a clock tick during it would show the auth counted
    // and the reader still awaited.
    if (_live == live) _readerAfter ??= _elapsed;
    var news = false;
    try {
      for (final auth in auths) {
        if (await live.take(auth)) news = true;
      }
    } catch (e, st) {
      // An engine missing is the round's crack's to report; else, a bug.
      final line =
          '[ReaderKeyWizard] live crack failed: ${LogService.describe(e, st)}';
      e is NativeEngineUnavailable
          ? LogService.warn(line)
          : LogService.error(line);
      if (_live == live) {
        _endLive();
        _showCapture();
      }
      return;
    }
    if (_live != live) return;
    // Only news restarts the wait; the reader going round again does not.
    if (news) {
      _settle?.cancel();
      _settle = live.complete ? _stopOnceSettled() : null;
    }
    _showCapture();
  }

  /// Stops the capture after [liveSettle], or once it is under way if it is
  /// still starting then.
  Timer _stopOnceSettled() => Timer(liveSettle, () {
    if (_state is WizardCapturing) {
      unawaited(
        guarded('[ReaderKeyWizard] stop', () => _finishCapture(byItself: true)),
      );
    } else {
      _settle = _stopOnceSettled();
    }
  });

  void _endLive() {
    _settle?.cancel();
    _settle = null;
    _quietTimer?.cancel();
    _quietTimer = null;
    _live?.dispose();
    _live = null;
  }

  /// Stops an emulation no round will be read back from.
  Future<void> _stopUnread() {
    _endLive();
    return guarded('[ReaderKeyWizard] stop unread', _device.stopEmulation);
  }

  /// Keeps what the round showed live, for after it.
  void _keepLive() {
    // Null for a test round: only a capture is followed live.
    _lastLive = _liveView();
    _lastVerdicts = _verdictsSoFar;
  }

  /// Stops emulating and works out what the reader did.
  Future<void> _finish() async {
    // The live timers run on: none acts on a round stopping, and the stop
    // ends them.
    _clock?.cancel();
    // For the screen while it stops.
    _keepLive();
    _emit(const WizardBusy(finishing: true));
    final bool vouched;
    try {
      vouched = await _device.stopEmulation();
    } catch (e, st) {
      LogService.warn(
        '[ReaderKeyWizard] stop failed: ${LogService.describe(e, st)}',
      );
      return _failRead(ReaderKeyWizardError.stopUnconfirmed);
    } finally {
      // Again once stopped: the app sends its last auths as it closes.
      _keepLive();
      _endLive();
    }
    if (!vouched) {
      LogService.warn(
        '[ReaderKeyWizard] the emulation ended before the answer, or its stop '
        'went unanswered',
      );
      return _failRead(ReaderKeyWizardError.stopUnconfirmed);
    }
    _readPending = true;
    await _readRound();
  }

  /// Says why the round cannot be read back; a test stopped unanswered has
  /// nothing to record, so the tests stop there all the same.
  void _failRead(ReaderKeyWizardError error) {
    if (_test case final test? when _answer == _Answer.stop) {
      LogService.warn('[ReaderKeyWizard] stopped test not read: ${error.name}');
      return _stopTests(test);
    }
    _emit(WizardFailed(error));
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
    final test = _test;
    if (test != null && _answer == _Answer.again) return _startTest(test);
    if (test != null && _answer == _Answer.stop) return _stopTests(test);
    if (_answer == _Answer.opened) {
      _history.add((test: test!, opened: true, reached: _reached));
      final opened = WizardOpened(
        test,
        _dump,
        more: _moreAfter(test),
        verdicts: _lastVerdicts,
      );
      _lastOpened = opened;
      return _emit(opened);
    }
    if (test != null && !_missed) {
      _history.add((test: test, opened: false, reached: _reached));
    }
    if (test == null && !_missed && slots.any((s) => s.keys.isNotEmpty)) {
      return _emit(
        WizardCaptured(elapsed: _elapsed, live: _lastLive, byItself: _byItself),
      );
    }
    await _next();
  }

  /// Reads the round back into what the run knows. False when it emitted why
  /// it could not.
  Future<bool> _readBack() async {
    final [shadow, bytes] = await Future.wait([
      _device.read(_shadowPath),
      _device.read(pathEmulationLog),
    ]);
    // All read: what fails from here on, reading again would not mend.
    _readPending = false;
    final written = shadow == null ? null : _parseShadow(shadow);

    if (bytes == null) {
      LogService.warn('[ReaderKeyWizard] no emulation log after the stop');
      _failRead(ReaderKeyWizardError.noEmulationLog);
      return false;
    }
    final parsed = parseReaderAuthLog(
      utf8.decode(bytes, allowMalformed: true),
      cuid: _dump.cuid,
    );
    if (parsed == null) {
      LogService.warn('[ReaderKeyWizard] the emulation log has no End');
      _failRead(ReaderKeyWizardError.emulationLogCutShort);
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
        _failRead(ReaderKeyWizardError.emulationLogUnreadable);
        return false;
      }
    }

    await _crack(parsed.nonces);

    // A sector past the card's has no key to hold.
    final auths = [
      for (final auth in parsed.auths)
        if (auth.sector < _dump.type.sectors) auth,
    ];
    final round = {
      for (final auth in auths)
        (auth.sector, auth.keyType): _dump.keyOf(auth.sector, auth.keyType),
    };
    // A test repeated or stopped unanswered is not one tested.
    final unanswered = _answer == _Answer.again || _answer == _Answer.stop;
    if (round.isNotEmpty && !unanswered) _rounds.add(round);
    _reached = Map.unmodifiable({
      for (final auth in auths)
        (auth.sector, auth.keyType): (
          key: round[(auth.sector, auth.keyType)],
          // As followed live: one auth that passed makes it the reader's.
          verdict: auth.ok > 0
              ? ReaderKeyVerdict.accepted
              : ReaderKeyVerdict.refused,
        ),
    });
    // A test the reader got to none of the keys of was cut short, as by the
    // Flipper leaving the field: it runs again.
    final test = _test;
    _missed = test == null
        ? round.isEmpty
        : !round.keys.any(test.keys.containsKey);
    for (final found in _finding) {
      for (final auth in auths) {
        final slot = (auth.sector, auth.keyType);
        found.seen.add(slot);
        if (auth.failed > 0) found.plainFailed.add(slot);
        if (auth.nestedFailed > 0) found.nestedFailed.add(slot);
      }
    }
    if (written != null) _takeWritten(written);
    _shadowUnread = false;
    return true;
  }

  /// Takes the card as the reader left it, a key it wrote being one it chose:
  /// tested first.
  void _takeWritten(MfcDump written) {
    for (var sector = 0; sector < written.type.sectors; sector++) {
      for (final keyType in MfcKeyType.values) {
        final key = written.keyOf(sector, keyType);
        if (key == null || key == _dump.keyOf(sector, keyType)) continue;
        for (final found in _finding) {
          final keys = found.keys.putIfAbsent((sector, keyType), () => []);
          if (!keys.contains(key)) keys.insert(0, key);
        }
      }
    }
    _dump = written;
  }

  /// Leaves the tests at [test], unanswered: it does not count, so the test
  /// that goes on takes its number.
  void _stopTests(ReaderKeyTest test) {
    _tests = test.number - 1;
    if (_lastOpened case final opened?) {
      return _emit(
        WizardOpened(
          opened.test,
          opened.dump,
          more: _moreAfter(opened.test),
          verdicts: opened.verdicts,
        ),
      );
    }
    _emit(WizardStopped(test));
  }

  /// Whether a test is left to follow [opened], one that opened.
  bool _moreAfter(ReaderKeyTest opened) =>
      _tests < readerKeyTestCap && _untested(also: opened.keys) != null;

  /// Emulates the next combination not yet met, the same one again when the
  /// reader missed it, or says why there is none.
  Future<void> _next() async {
    if (_missed) {
      final test = _test;
      if (test == null) {
        return _emit(const WizardStuck(ReaderKeyStuck.noReader));
      }
      return _startTest(test);
    }
    final keys = _untested();
    if (keys == null || _tests >= readerKeyTestCap) {
      if (_lastOpened case final opened?) {
        return _emit(
          WizardOpened(
            opened.test,
            opened.dump,
            more: false,
            verdicts: opened.verdicts,
          ),
        );
      }
      return _emit(
        WizardStuck(
          keys != null
              ? ReaderKeyStuck.tooMany
              : slots.any((s) => s.keys.isNotEmpty)
              ? ReaderKeyStuck.allTested
              : ReaderKeyStuck.noKeys,
        ),
      );
    }
    await _startTest(ReaderKeyTest(++_tests, keys));
  }

  Future<void> _startTest(ReaderKeyTest test) async {
    _test = test;
    for (final MapEntry(key: (sector, keyType), value: key)
        in test.keys.entries) {
      _dump = _dump.withKey(sector, keyType, key);
    }
    await _startRound();
  }

  /// The keys of the test after this one should it not open, the reader
  /// getting no further than it has, or through every sector key of the test
  /// while it has made an auth to none; null when no test follows.
  Map<ReaderSlot, String>? _nextIfShut() {
    final test = _test!;
    if (_tests >= readerKeyTestCap) return null;
    final touched = {...?_verdicts?.keys};
    final reached = touched.any(test.keys.containsKey)
        ? touched
        : test.keys.keys;
    return _untested(
      also: {
        for (final (sector, keyType) in reached)
          if (sector < _dump.type.sectors)
            (sector, keyType): _dump.keyOf(sector, keyType),
      },
    );
  }

  /// The first combination no round met, nor [also]: of the keys found, then
  /// of the candidates; null when every one was.
  Map<ReaderSlot, String>? _untested({
    Map<ReaderSlot, String?>? also,
    bool? deeper,
  }) {
    final slots = _slotsOf(deeper: deeper ?? _deeper);
    return _firstUnmet(slots, blank: false, also: also) ??
        (slots.any((s) => s.candidates.length > s.keys.length)
            ? _firstUnmet(slots, blank: true, also: also)
            : null);
  }

  /// The first combination of [slots] no round met, nor [also], each sector
  /// key with keys taking its keys, or its candidates when [blank], in turn,
  /// the last turning fastest; null when every one was.
  Map<ReaderSlot, String>? _firstUnmet(
    List<ReaderKeySlot> slots, {
    required bool blank,
    Map<ReaderSlot, String?>? also,
  }) {
    final dims = [
      for (final slot in slots)
        if (slot.keys.isNotEmpty)
          (slot.slot, blank ? slot.candidates : slot.keys),
    ];
    if (dims.isEmpty) return null;
    final at = List.filled(dims.length, 0);
    while (true) {
      final keys = {
        for (var i = 0; i < dims.length; i++) dims[i].$1: dims[i].$2[at[i]],
      };
      final met = _metTo(keys, dims, also);
      if (met == null) return keys;
      // Every combination agreeing up to that sector key meets the same
      // round: on past them all.
      at.fillRange(met + 1, at.length, 0);
      var i = met;
      while (i >= 0 && ++at[i] == dims[i].$2.length) {
        at[i] = 0;
        i--;
      }
      if (i < 0) return null;
    }
  }

  /// How far into [dims] the rounds [keys] would meet go, the shortest of
  /// them; null when it meets none.
  int? _metTo(
    Map<ReaderSlot, String> keys,
    List<(ReaderSlot, List<String>)> dims,
    Map<ReaderSlot, String?>? also,
  ) {
    int? shortest;
    for (final round in _rounds.followedBy([?also])) {
      final depth = dims.lastIndexWhere((d) => round.containsKey(d.$1));
      // One that got to none of them, when others did, was cut short.
      if (depth < 0 || (shortest != null && depth >= shortest)) continue;
      if (round.entries.every(
        (e) => (keys[e.key] ?? _dump.keyOf(e.key.$1, e.key.$2)) == e.value,
      )) {
        shortest = depth;
      }
    }
    return shortest;
  }

  /// Writes the card [opened] holds to [path], a `.nfc`, unless a file is
  /// there or a shadow beside it, which the Flipper would load in its place.
  /// Saved before, the file is renamed to [path] instead.
  Future<ReaderKeySave> save(String path, WizardOpened opened) async {
    final number = opened.test.number;
    final earlier = _savedTo[number];
    if (earlier == path) return ReaderKeySave.saved;
    // To a volume blind to case, the file itself is there.
    final recased = earlier?.toLowerCase() == path.toLowerCase();
    var writing = false;
    try {
      if (!recased &&
          (await _device.size(path) != null ||
              await _device.size(_shadowOf(path)) != null)) {
        return ReaderKeySave.exists;
      }
      if (earlier != null) {
        await _device.rename(earlier, path);
      } else {
        writing = true;
        await _device.write(path, opened.dump.render());
      }
    } catch (e, st) {
      LogService.warn(
        '[ReaderKeyWizard] save to $path failed: ${LogService.describe(e, st)}',
      );
      // No file was there: what is now is this save's, cut short.
      if (writing) {
        await guarded('[ReaderKeyWizard] remove a cut save', () async {
          await _device.delete(path);
        });
      }
      return ReaderKeySave.failed;
    }
    _savedTo[number] = path;
    if (!_disposed) notifyListeners();
    return ReaderKeySave.saved;
  }

  static MfcDump _parseShadow(List<int> bytes) {
    try {
      return MfcDump.parse(utf8.decode(bytes));
    } on FormatException catch (e) {
      throw _ShadowUnreadable(e);
    }
  }

  /// Cracks this round's nonces into [_finding], and the sector keys whose
  /// attack threw into [_crackFailed]; throws [NativeEngineUnavailable] when
  /// there is no engine to attack with, which no later round will have either.
  Future<void> _crack(List<MfKey32Nonce> nonces) async {
    final groups = groupReaderNonces(nonces);
    if (groups.isEmpty) return;
    // A test's reader fails with the keys it was found to try, and a
    // capture's with those found live: those open their nonces without an
    // attack.
    KnownKeyFilter found;
    try {
      found = _filterOver({
        for (final keys in _found.keys.values) ...keys,
        ...?_lastLive?.keys.map((k) => k.key),
      });
    } catch (e, st) {
      LogService.warn(
        '[ReaderKeyWizard] filter over keys found unavailable: '
        '${LogService.describe(e, st)}',
      );
      found = const NoKnownKeys();
    }
    try {
      for (final group in groups) {
        final sector = int.tryParse(group.first.sectorName);
        final keyType = MfcKeyType.ofLetter(group.first.keyName);
        if (sector == null || keyType == null) continue;
        final slot = (sector, keyType);
        final recovery = await recoverReaderKeys(
          group,
          recoverer: _recoverer,
          filterOver: _filterOver,
          dictionaries: found,
          shouldStop: () => _disposed,
          logTag: 'ReaderKeyWizard',
        );
        if (recovery.failure case (:final error, :final stack)) {
          if (error is NativeEngineUnavailable) {
            Error.throwWithStackTrace(error, stack);
          }
          _crackFailed.add(slot);
          LogService.error(
            '[ReaderKeyWizard] mfkey32 failed on ${slot.$1}/${slot.$2.name}: '
            '${LogService.describe(error, stack)}',
          );
        }
        // Found in the order the reader first tried them, those found before
        // among them; reversed, the end of the reader's turn goes first.
        for (final found in _finding) {
          final known = found.keys.putIfAbsent(slot, () => []);
          for (final key in recovery.keys.reversed) {
            final hex = formatMifareKey(key.toInt());
            if (!known.contains(hex)) known.add(hex);
          }
        }
        if (_disposed) break;
      }
    } finally {
      found.dispose();
    }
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
    _clock?.cancel();
    _endLive();
    // Left emulating, the Flipper would answer the reader until someone
    // closed the NFC app by hand. A start still under way stops itself.
    if (_emulating) {
      unawaited(
        guarded('[ReaderKeyWizard] stop on dispose', _device.stopEmulation),
      );
    }
    super.dispose();
  }
}

/// What rounds showed of the reader's sector keys.
class _Found {
  /// Every sector key the reader authenticated to.
  final seen = <ReaderSlot>{};

  /// Those it made a plain auth to that failed: its own nonces can say its key.
  final plainFailed = <ReaderSlot>{};

  /// Those it reached inside another's session with a key the dump lacked.
  final nestedFailed = <ReaderSlot>{};

  final keys = <ReaderSlot, List<String>>{};

  bool nestedOnly(ReaderSlot slot) =>
      nestedFailed.contains(slot) && !plainFailed.contains(slot);

  Iterable<String> keysOf(ReaderSlot slot, List<ReaderSlot> sorted) =>
      nestedOnly(slot)
      ? {...?keys[slot], for (final other in sorted) ...?keys[other]}
      : keys[slot] ?? const [];
}

/// Sector keys by sector, key A before B.
int compareReaderSlots(ReaderSlot a, ReaderSlot b) =>
    a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.index.compareTo(b.$2.index);
