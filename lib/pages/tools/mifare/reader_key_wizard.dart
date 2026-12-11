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

import '../../../services/guarded.dart';
import '../../../services/logging.dart';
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
  /// The file's bytes, or null when there is no such file.
  Future<List<int>?> read(String path);

  /// The file's size, or null when there is no such file.
  Future<int?> size(String path);

  /// Writes [text] to [path], making its folder.
  Future<void> write(String path, String text);

  /// Removes [path]. One already gone is not an error.
  Future<void> delete(String path);

  /// Emulates the card in [path]. False when the Flipper refused.
  Future<bool> startEmulation(String path);

  /// Stops emulating. Returns once the firmware has written its files.
  Future<void> stopEmulation();
}

enum ReaderKeyWizardError {
  /// The Flipper did not start emulating the dump.
  emulate,

  /// Reading or writing the Flipper's SD card failed.
  storage,

  /// No auth summary after emulating: firmware that does not write one, or
  /// that could not save it - or the nonces with it.
  noAuthSummary,

  /// The auth summary was cut short, as on a full SD card.
  authSummaryCutShort,
}

/// One sector key the reader authenticated to in a round.
class ReaderKeySlot {
  const ReaderKeySlot({
    required this.auth,
    required this.dumpKey,
    required this.candidates,
    required this.crackFailed,
    required this.readerWroteKey,
  });

  /// How its auths ended this round.
  final ReaderAuth auth;

  int get sector => auth.sector;
  MfcKeyType get keyType => auth.keyType;

  /// The key the dump held this round, null when unknown.
  final String? dumpKey;

  /// Keys cracked for it in any round and not yet ruled out, in the order
  /// found.
  final List<String> candidates;

  /// An attack on its nonces threw this round, so they may hold a key that is
  /// not among [candidates].
  final bool crackFailed;

  /// The reader wrote [dumpKey] into the card this round: a key it chose,
  /// which putting a candidate in its place would undo.
  final bool readerWroteKey;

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

/// Nothing running: a round can start.
class WizardIdle extends ReaderKeyWizardState {
  const WizardIdle();
}

/// Talking to the Flipper or cracking: nothing to do but wait.
class WizardBusy extends ReaderKeyWizardState {
  const WizardBusy();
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

  /// The size `.mfkey32.log` had when this round began: what lies past it is
  /// this round's.
  int _logOffset = 0;

  final _candidates = <(int, MfcKeyType), List<String>>{};
  var _readerWrote = const <(int, MfcKeyType)>{};
  final _ruledOut = <(int, MfcKeyType, String)>{};

  MfcDump get dump => _dump;
  ReaderKeyWizardState get state => _state;

  String get dumpPath => '$readerKeyWizardFolder/${_hexUid(_dump.uid)}.nfc';

  /// Where the firmware saves the card once the reader has written to it,
  /// and what it then loads in place of [dumpPath].
  String get _shadowPath => '${dumpPath.substring(0, dumpPath.length - 4)}.shd';

  /// Puts [key] in the dump for the next round.
  void useKey(int sector, MfcKeyType keyType, String key) {
    _dump = _dump.withKey(sector, keyType, key);
    notifyListeners();
  }

  /// Uploads the dump and emulates it.
  Future<void> startRound() async {
    if (_state is WizardBusy || _state is WizardEmulating) return;
    _emit(const WizardBusy());
    try {
      await _device.write(dumpPath, _dump.render());
      // Loaded in place of the dump. Whatever the reader wrote is in the dump
      // already: the last round read it back.
      await _device.delete(_shadowPath);
      // Left from an earlier emulation, it would pass for this round's.
      await _device.delete(pathReaderAuthLog);
      _logOffset = await _device.size(pathNonceLog) ?? 0;
    } catch (e, st) {
      return _fail(ReaderKeyWizardError.storage, 'prepare', e, st);
    }
    final bool started;
    try {
      started = await _device.startEmulation(dumpPath);
    } catch (e, st) {
      return _fail(ReaderKeyWizardError.emulate, 'start', e, st);
    }
    if (!started) {
      LogService.warn('[ReaderKeyWizard] the Flipper did not emulate');
      return _emit(const WizardFailed(ReaderKeyWizardError.emulate));
    }
    _emit(const WizardEmulating());
  }

  /// Stops emulating and works out what the reader did.
  Future<void> finishRound() async {
    if (_state is! WizardEmulating) return;
    _emit(const WizardBusy());
    final String authText;
    final List<MfKey32Nonce> nonces;
    try {
      await _device.stopEmulation();
      final shadow = await _device.read(_shadowPath);
      if (shadow != null) {
        final written = MfcDump.parse(utf8.decode(shadow));
        _readerWrote = {
          for (var s = 0; s < written.type.sectors; s++)
            for (final t in MfcKeyType.values)
              if (written.keyOf(s, t) != _dump.keyOf(s, t)) (s, t),
        };
        _dump = written;
      } else {
        _readerWrote = const {};
      }
      final auths = await _device.read(pathReaderAuthLog);
      if (auths == null) {
        return _emit(const WizardFailed(ReaderKeyWizardError.noAuthSummary));
      }
      authText = utf8.decode(auths, allowMalformed: true);
      final log = await _device.read(pathNonceLog) ?? const [];
      // Shorter than at the start, it was replaced: all of it is new.
      final tail = log.length < _logOffset ? log : log.sublist(_logOffset);
      nonces = KeyNonceParser.parse(utf8.decode(tail, allowMalformed: true))
          .where((n) => n.uid == _dump.cuid)
          .toList();
    } catch (e, st) {
      return _fail(ReaderKeyWizardError.storage, 'read back', e, st);
    }
    final auths = parseReaderAuthLog(authText, cuid: _dump.cuid);
    if (auths == null) {
      return _emit(
        const WizardFailed(ReaderKeyWizardError.authSummaryCutShort),
      );
    }

    final crackFailed = await _crack(nonces);
    if (_disposed) return;

    final slots = <ReaderKeySlot>[];
    for (final auth in auths) {
      final slot = (auth.sector, auth.keyType);
      final dumpKey = auth.sector < _dump.type.sectors
          ? _dump.keyOf(auth.sector, auth.keyType)
          : null;
      // Tried this round and not taken: not the reader's.
      if (dumpKey != null && auth.ok == 0 && auth.failed > 0) {
        _ruledOut.add((auth.sector, auth.keyType, dumpKey));
      }
      slots.add(
        ReaderKeySlot(
          auth: auth,
          dumpKey: dumpKey,
          candidates: [
            for (final key in _candidates[slot] ?? const <String>[])
              if (!_ruledOut.contains((auth.sector, auth.keyType, key))) key,
          ],
          crackFailed: crackFailed.contains(slot),
          readerWroteKey: _readerWrote.contains(slot),
        ),
      );
    }
    _emit(WizardRoundDone(List.unmodifiable(slots)));
  }

  /// Writes the dump to [path], unless a file is there. False when one is.
  Future<bool> save(String path) async {
    if (await _device.size(path) != null) return false;
    await _device.write(path, _dump.render());
    return true;
  }

  /// Cracks this round's nonces into [_candidates]. Returns the sector keys
  /// whose attack threw.
  Future<Set<(int, MfcKeyType)>> _crack(List<MfKey32Nonce> nonces) async {
    final failed = <(int, MfcKeyType)>{};
    for (final group in groupReaderNonces(nonces)) {
      final sector = int.tryParse(group.first.sectorName);
      final keyType = switch (group.first.keyName) {
        'A' => MfcKeyType.a,
        'B' => MfcKeyType.b,
        _ => null,
      };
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

  void _fail(ReaderKeyWizardError error, String what, Object e, StackTrace st) {
    LogService.warn(
      '[ReaderKeyWizard] $what failed: ${LogService.describe(e, st)}',
    );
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
    // closed the NFC app by hand.
    if (_state is WizardEmulating) {
      unawaited(
        guarded('[ReaderKeyWizard] stop on dispose', _device.stopEmulation),
      );
    }
    super.dispose();
  }
}

String _hexUid(List<int> uid) =>
    uid.map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase()).join();
