// The reader-key wizard: learns the keys a reader uses from the Flipper
// emulating a card at it.
//
// Each round uploads the dump, emulates it until the user says the reader is
// done, then reads what the firmware wrote when emulation stopped: the nonces
// of the reader's failed plain auths in `.mfkey32.log`, and per sector key how
// its auths ended in `.mfkey32_auths.log`. Keys cracked from the nonces become
// candidates; the user puts one in the dump and runs another round, and an
// auth that passes says the reader uses it.
//
// What emulation cannot give: a sector the reader opens only after another,
// inside that sector's session. Its nonce goes out encrypted under the dump's
// key, so a reader with another key answers a nonce nobody can see.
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
import 'mfkey32_api.dart';
import 'mfkey32_models.dart';
import 'mfkey32_recoverer.dart';
import 'reader_auth_log.dart';
import 'reader_key_recovery.dart';
import 'recover_routing.dart';

/// Where the wizard keeps the dump it emulates. Hidden, so the NFC app's
/// browser does not list a card mid-way through being learnt.
const readerKeyWizardFolder = '/ext/nfc/.reader_keys';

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

  /// No auth summary after emulating: firmware that does not write one, or
  /// that could not save it - or the nonces with it.
  noAuthSummary,

  /// The auth summary was cut short, as on a full SD card.
  authSummaryCutShort,

  /// The auth summary has lines, and none this app can read as this card's.
  authSummaryUnreadable,

  /// The emulation ended before Done, or the Flipper did not answer the
  /// stop: what it saved may be partial, or not this round's.
  stopUnconfirmed,

  /// The card as the reader left it would not parse. It stays on the Flipper
  /// until a new run for this UID starts over from a blank card.
  shadowUnreadable,

  /// This build of the app has no key recovery engine.
  engineUnavailable;

  /// Whether trying again can come out otherwise.
  bool get retryable => this != shadowUnreadable && this != engineUnavailable;
}

/// One sector key the reader authenticated to in a round.
class ReaderKeySlot {
  const ReaderKeySlot({
    required this.auth,
    required this.dumpKey,
    required this.candidates,
    required this.crackFailed,
    required this.readerWroteKey,
    this.otherKeys = const [],
  });

  /// How its auths ended this round.
  final ReaderAuth auth;

  int get sector => auth.sector;
  MfcKeyType get keyType => auth.keyType;

  /// The key the dump held this round, null when unknown.
  final String? dumpKey;

  /// Keys cracked for it in any round, those the reader refused in fewer
  /// rounds first, then in the order found. A refused one stays: a reader
  /// trying two keys may have been lifted away before the right one.
  final List<String> candidates;

  /// An attack on its nonces threw this round, so they may hold a key that is
  /// not among [candidates].
  final bool crackFailed;

  /// The reader wrote [dumpKey] into the card this round: a key it chose,
  /// which putting a candidate in its place would undo.
  final bool readerWroteKey;

  /// Keys the reader opened its other sector keys with this run, then keys
  /// cracked for those, none refused here: the one way to a sector the
  /// reader reaches only nested, since readers often use one key for several.
  final List<String> otherKeys;

  /// The reader authenticated with the dump's key: it is the reader's.
  bool get opened => auth.ok > 0;

  /// Reached only inside another sector's session, so emulation cannot
  /// recover its key.
  bool get nestedOnly =>
      auth.nestedFailed > 0 && auth.failed == 0 && auth.ok == 0;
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

/// The Flipper is emulating the dump: hold it to the reader, then finish.
class WizardEmulating extends ReaderKeyWizardState {
  const WizardEmulating();
}

/// A round is over. [slots] is empty when no reader authenticated.
class WizardRoundDone extends ReaderKeyWizardState {
  const WizardRoundDone(this.slots);
  final List<ReaderKeySlot> slots;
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
  }) : _dump = MfcDump.blank(uid: uid, type: type),
       _recoverer = recoverer ?? NativeMfKey32Recoverer(),
       _filterOver = filterOver ?? nativeKnownKeyFilter;

  final ReaderKeyDevice _device;
  final MfKey32Recoverer _recoverer;
  final KnownKeyFilter Function(Iterable<String> keys) _filterOver;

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

  /// The size `.mfkey32.log` had when this round began: what lies past it is
  /// this round's.
  int _logOffset = 0;

  /// Keys put in since the dump was last uploaded, laid over a shadow read
  /// back at the next start.
  final _pendingKeys = <(int, MfcKeyType, String)>[];

  final _candidates = <(int, MfcKeyType), List<String>>{};

  /// Rounds in which a key was in the dump, the reader tried its sector key,
  /// and none of those auths passed.
  final _refusals = <(int, MfcKeyType, String), int>{};

  /// Keys a reader auth passed with, in the order first seen.
  final _opened = <String>{};

  MfcDump get dump => _dump;
  ReaderKeyWizardState get state => _state;

  bool get _roundRunning => _state is WizardBusy || _state is WizardEmulating;

  String get _base => '$readerKeyWizardFolder/${_dump.uidHex}';

  String get dumpPath => '$_base.nfc';

  /// Where the firmware saves the card once the reader has written to it,
  /// and what it then loads in place of [dumpPath].
  String get _shadowPath => '$_base.shd';

  /// Puts [key] in the dump for the next round. Ignored while a round runs or
  /// waits to be read back: the round is judged against the dump it emulated.
  void useKey(int sector, MfcKeyType keyType, String key) {
    if (_roundRunning || _readPending) return;
    _dump = _dump.withKey(sector, keyType, key);
    _pendingKeys.add((sector, keyType, key));
    notifyListeners();
  }

  /// Uploads the dump and emulates it.
  Future<void> startRound() async {
    if (_roundRunning) return;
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
      await _device.delete(pathReaderAuthLog);
      _logOffset = await _device.size(pathNonceLog) ?? 0;
    } on _ShadowUnreadable catch (e, st) {
      return _fail(ReaderKeyWizardError.shadowUnreadable, 'shadow', e, st);
    } catch (e, st) {
      return _fail(ReaderKeyWizardError.storage, 'prepare', e, st);
    }
    if (_disposed) return;
    final EmulateError? refused;
    try {
      refused = await _device.startEmulation(dumpPath);
    } catch (e, st) {
      return _fail(ReaderKeyWizardError.emulate, 'start', e, st);
    }
    if (refused == null) _shadowUnread = true;
    if (_disposed) {
      // The page went while this started: the reader would go on talking to
      // an emulation nobody can stop.
      if (refused == null) {
        await guarded(
          '[ReaderKeyWizard] stop after dispose',
          _device.stopEmulation,
        );
      }
      return;
    }
    _emit(switch (refused) {
      null => const WizardEmulating(),
      EmulateError.busy => const WizardFailed(ReaderKeyWizardError.busy),
      _ => const WizardFailed(ReaderKeyWizardError.emulate),
    });
  }

  /// Stops emulating and works out what the reader did.
  Future<void> finishRound() async {
    if (_state is! WizardEmulating) return;
    _emit(const WizardBusy(finishing: true));
    final bool vouched;
    try {
      vouched = await _device.stopEmulation();
    } catch (e, st) {
      return _fail(ReaderKeyWizardError.stopUnconfirmed, 'stop', e, st);
    }
    if (!vouched) {
      LogService.warn(
        '[ReaderKeyWizard] the emulation ended before Done, or its stop went '
        'unanswered',
      );
      return _emit(const WizardFailed(ReaderKeyWizardError.stopUnconfirmed));
    }
    _readPending = true;
    await _readRound();
  }

  /// Tries again what failed: reading a round back when the Flipper vouched
  /// for its files, otherwise a new round.
  Future<void> retry() async {
    if (_state is! WizardFailed) return;
    if (!_readPending) return startRound();
    _emit(const WizardBusy(finishing: true));
    await _readRound();
  }

  Future<void> _readRound() async {
    try {
      await _readBack();
    } on _ShadowUnreadable catch (e, st) {
      _fail(ReaderKeyWizardError.shadowUnreadable, 'shadow', e, st);
    } on NativeEngineUnavailable catch (e, st) {
      // A build without the engine: no user of it can recover a key.
      _fail(
        ReaderKeyWizardError.engineUnavailable,
        'mfkey32',
        e,
        st,
        alert: true,
      );
    } catch (e, st) {
      _fail(ReaderKeyWizardError.storage, 'read back', e, st);
    }
  }

  Future<void> _readBack() async {
    final shadow = await _device.read(_shadowPath);
    final summary = await _device.read(pathReaderAuthLog);
    final parsed = summary == null
        ? null
        : parseReaderAuthLog(
            utf8.decode(summary, allowMalformed: true),
            cuid: _dump.cuid,
          );
    // Only a failed plain auth logs nonces.
    final log = parsed != null && parsed.auths.any((a) => a.failed > 0)
        ? await _device.read(pathNonceLog) ?? const <int>[]
        : const <int>[];
    // All read: what fails from here on, reading again would not mend.
    _readPending = false;
    final written = shadow == null ? null : _parseShadow(shadow);

    if (summary == null) {
      LogService.warn('[ReaderKeyWizard] no auth summary after the stop');
      return _emit(const WizardFailed(ReaderKeyWizardError.noAuthSummary));
    }
    if (parsed == null) {
      LogService.warn('[ReaderKeyWizard] the auth summary has no End');
      return _emit(
        const WizardFailed(ReaderKeyWizardError.authSummaryCutShort),
      );
    }
    if (parsed.skipped > 0) {
      LogService.warn(
        '[ReaderKeyWizard] ${parsed.skipped} auth summary lines not for this '
        'card or not understood',
      );
      // The reader did authenticate: "no reader came" would send the user
      // back to it for nothing.
      if (parsed.auths.isEmpty) {
        return _emit(
          const WizardFailed(ReaderKeyWizardError.authSummaryUnreadable),
        );
      }
    }

    // Shorter than at the start, it was replaced: all of it is new.
    final tail = log.length < _logOffset ? log : log.sublist(_logOffset);
    final nonces = KeyNonceParser.parse(utf8.decode(tail, allowMalformed: true))
        .where((n) => n.uid == _dump.cuid)
        .toList();
    final readerWrote = {
      if (written != null)
        for (var s = 0; s < written.type.sectors; s++)
          for (final t in MfcKeyType.values)
            if (written.keyOf(s, t) != _dump.keyOf(s, t)) (s, t),
    };
    final dump = written ?? _dump;

    final crackFailed = await _crack(nonces);
    if (_disposed) return;
    // Only now: a round read back again must find the dump it emulated.
    _dump = dump;
    _shadowUnread = false;

    String? keyOf((int, MfcKeyType) slot) =>
        slot.$1 < dump.type.sectors ? dump.keyOf(slot.$1, slot.$2) : null;
    for (final auth in parsed.auths) {
      final slot = (auth.sector, auth.keyType);
      final dumpKey = keyOf(slot);
      if (dumpKey == null) continue;
      if (auth.ok > 0) _opened.add(dumpKey);
      // A slot the reader wrote held two keys this round, and the counts do
      // not say which its failures were against. A nested failure refuses
      // the key as a plain one does.
      if (!readerWrote.contains(slot) &&
          auth.ok == 0 &&
          auth.failed + auth.nestedFailed > 0) {
        _refusals.update(
          (auth.sector, auth.keyType, dumpKey),
          (n) => n + 1,
          ifAbsent: () => 1,
        );
      }
    }

    final slots = <ReaderKeySlot>[];
    for (final auth in parsed.auths) {
      final slot = (auth.sector, auth.keyType);
      final dumpKey = keyOf(slot);
      int refused(String key) => _refusals[(slot.$1, slot.$2, key)] ?? 0;
      // Stable, so keys refused as often stay in the order found.
      final ranked = [...?_candidates[slot]];
      mergeSort(ranked, compare: (a, b) => refused(a).compareTo(refused(b)));
      final otherKeys = <String>{
        ..._opened,
        for (final MapEntry(:key, :value) in _candidates.entries)
          if (key != slot) ...value,
      }.where((k) => k != dumpKey && refused(k) == 0);
      slots.add(
        ReaderKeySlot(
          auth: auth,
          dumpKey: dumpKey,
          candidates: ranked,
          crackFailed: crackFailed.contains(slot),
          readerWroteKey: readerWrote.contains(slot),
          otherKeys: List.unmodifiable(otherKeys),
        ),
      );
    }
    _emit(WizardRoundDone(List.unmodifiable(slots)));
  }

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

  /// Cracks this round's nonces into [_candidates]. Returns the sector keys
  /// whose attack threw; throws [NativeEngineUnavailable] when there is no
  /// engine to attack with, which no later round will have either.
  Future<Set<(int, MfcKeyType)>> _crack(List<MfKey32Nonce> nonces) async {
    final failed = <(int, MfcKeyType)>{};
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
      final known = _candidates.putIfAbsent(slot, () => []);
      for (final key in recovery.keys) {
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
    if (_state is WizardEmulating) {
      unawaited(
        guarded('[ReaderKeyWizard] stop on dispose', _device.stopEmulation),
      );
    }
    super.dispose();
  }
}
