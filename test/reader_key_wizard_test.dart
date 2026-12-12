// The reader-key wizard's runs, against a Flipper that answers the way the
// Unleashed firmware does when an emulation asked for its log stops: its nonce
// lines and auth counts in `.mfc_emulation.log`, rewritten, and a `.shd` saved
// when the reader wrote to the card.
//
// What goes wrong quietly here: another emulation's log taken for this
// round's, a stale `.shd` emulated in place of the re-keyed dump,
// what the reader wrote lost to a round that did not finish, a combination
// tested twice, or one never tested because another stood in for it.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/mifare/mfc_dump.dart';
import 'package:qunleashed/pages/tools/mifare/mfkey32_api.dart';
import 'package:qunleashed/pages/tools/mifare/mfkey32_models.dart';
import 'package:qunleashed/pages/tools/mifare/mfkey32_recoverer.dart';
import 'package:qunleashed/pages/tools/mifare/reader_auth_log.dart';
import 'package:qunleashed/pages/tools/mifare/reader_key_wizard.dart';
import 'package:qunleashed/services/emulate/service.dart' show EmulateError;
import 'package:qunleashed/services/native.dart';

import 'recover_reader_keys_test.dart'
    show FakeReaderCrack, FakeReaderKeys, keyHex, line, liveFailed;

const _uid = [0x11, 0x11, 0x11, 0x11];
const _cuid = 0x11111111;
const _ff = 'FFFFFFFFFFFF';

/// An auth-count line of the emulation log as the firmware writes it,
/// `%08lx` for the cuid.
String authLine(
  int sector,
  String key, {
  int ok = 0,
  int failed = 0,
  int nested = 0,
  int cuid = _cuid,
}) =>
    'Sec $sector key $key cuid ${cuid.toRadixString(16).padLeft(8, '0')} '
    'ok $ok failed $failed nested_failed $nested';

const _auth = authLine;

class FakeDevice implements ReaderKeyDevice {
  final files = <String, String>{};

  /// What the firmware does as emulation stops: given the files, change them.
  void Function(Map<String, String> files)? onStop;

  String? emulating;

  /// Why the Flipper will not emulate, when set.
  EmulateError? refuse;

  /// Firmware that does not know the emulation log.
  bool refuseLog = false;

  /// Firmware that sends a reader's auths as they happen, when asked.
  bool streams = false;
  void Function(String lines)? _onLive;

  /// Whether the last start asked for the auths as they happen.
  bool liveAsked = false;

  /// The auths the firmware sends as it closes, before it answers the stop.
  String? drainOnStop;
  Object? logThrows;
  int logRequests = 0;
  bool failWrites = false;

  /// Deletes throw, as from a card pulled.
  bool failDeletes = false;

  /// Writes stop halfway and throw, leaving what reached the card.
  bool cutWrites = false;

  /// Renames throw, as from a card pulled.
  bool failRenames = false;

  /// Asking a file's size throws, as over a link that dropped.
  bool failSizes = false;

  /// The firmware saves, and its answer to the exit is lost.
  bool stopUnanswered = false;
  Object? stopThrows;

  /// Paths whose next read fails, once each: a link that blips.
  final failReadOnce = <String>{};

  /// Held until completed, when set: a slow link.
  Completer<void>? holdWrite;
  Completer<void>? holdStart;
  Completer<void>? holdLog;
  Completer<void>? holdRead;
  Completer<void>? holdStop;

  int writes = 0;
  int starts = 0;
  int stops = 0;

  @override
  Future<List<int>?> read(String path) async {
    await holdRead?.future;
    if (failReadOnce.remove(path)) throw StateError('link dropped');
    final text = files[path];
    return text == null ? null : utf8.encode(text);
  }

  @override
  Future<int?> size(String path) async {
    if (failSizes) throw StateError('link dropped');
    final text = files[path];
    return text == null ? null : utf8.encode(text).length;
  }

  @override
  Future<void> write(String path, String text) async {
    writes++;
    await holdWrite?.future;
    if (failWrites) throw StateError('SD card removed');
    if (cutWrites) {
      files[path] = text.substring(0, text.length ~/ 2);
      throw StateError('SD card removed');
    }
    files[path] = text;
  }

  @override
  Future<void> delete(String path) async {
    if (failDeletes) throw StateError('SD card removed');
    files.remove(path);
  }

  @override
  Future<void> rename(String from, String to) async {
    if (failRenames) throw StateError('SD card removed');
    files[to] = files.remove(from)!;
  }

  @override
  bool get isLive => _onLive != null;

  /// Sends [lines] as the firmware does while the emulation runs.
  void pushLive(String lines) => _onLive?.call(lines);

  /// Kept past the stop, as a late end would come.
  void Function(EmulationEnd how)? _onEnded;

  /// The emulation ending on the Flipper's side, [how].
  void endOnFlipper(EmulationEnd how) => _onEnded!(how);

  @override
  Future<EmulateError?> startEmulation(
    String path, {
    void Function(String lines)? onLive,
    void Function(EmulationEnd how)? onEnded,
  }) async {
    starts++;
    _onEnded = onEnded;
    liveAsked = onLive != null;
    _onLive = null;
    await holdStart?.future;
    if (refuse == null) {
      emulating = path;
      if (streams) _onLive = onLive;
    }
    return refuse;
  }

  @override
  Future<bool> requestEmulationLog() async {
    logRequests++;
    await holdLog?.future;
    if (logThrows case final thrown?) throw thrown;
    return !refuseLog;
  }

  @override
  Future<bool> stopEmulation() async {
    stops++;
    await holdStop?.future;
    emulating = null;
    if (drainOnStop case final lines?) pushLive(lines);
    _onLive = null;
    onStop?.call(files);
    if (stopThrows case final thrown?) throw thrown;
    return !stopUnanswered;
  }

  /// The key the card being emulated holds.
  String? emulated(int sector, [MfcKeyType keyType = MfcKeyType.a]) =>
      MfcDump.parse(files[emulating]!).keyOf(sector, keyType);
}

/// The firmware's part of a round in which the reader made [lines] and its
/// auths ended as [auths].
void Function(Map<String, String>) readerRound(
  List<String> lines,
  List<String> auths,
) => (files) {
  files[pathEmulationLog] = '${[...lines, ...auths, 'End'].join('\n')}\n';
};

const _reader = readerRound;

/// A reader trying keys 1, 2 and 3 on sector 0 key A in turn, twice over:
/// each line pairs two of them, as the firmware pairs one failure with the
/// next.
List<String> threeKeys({int sector = 0}) => [
  line(1, 2, sector: sector, uid: _cuid),
  line(3, 1, sector: sector, uid: _cuid),
  line(2, 3, sector: sector, uid: _cuid),
];

/// Key [id] tried twice on [sector] key A.
List<String> _oneKey(int id, {int sector = 0}) => [
  line(id, id, sector: sector, uid: _cuid),
];

ReaderKeyWizard _wizard(
  FakeDevice device, {
  FakeReaderCrack? recoverer,
  bool? deeper,
}) {
  final wizard = ReaderKeyWizard(
    device: device,
    identity: MfcIdentity.generated(uid: _uid),
    recoverer: recoverer ?? FakeReaderCrack(),
    filterOver: FakeReaderKeys.new,
  );
  if (deeper != null) wizard.deeper = deeper;
  addTearDown(wizard.dispose);
  return wizard;
}

/// The firmware's part of a round in which the reader wrote [key] to
/// [sector]'s key A, then made [lines] and its auths ended as [auths].
void Function(Map<String, String>) _readerWriting(
  ReaderKeyWizard wizard,
  int sector,
  String key,
  List<String> lines,
  List<String> auths,
) => (files) {
  files[_shadowOf(wizard)] = MfcDump.parse(files[wizard.dumpPath]!)
      .withKey(sector, MfcKeyType.a, key)
      .render();
  _reader(lines, auths)(files);
};

String _shadowOf(ReaderKeyWizard wizard) =>
    wizard.dumpPath.replaceFirst('.nfc', '.shd');

ReaderKeyWizardError? _error(ReaderKeyWizard wizard) => switch (wizard.state) {
  WizardFailed(:final error) => error,
  _ => null,
};

ReaderKeyStuck? _stuck(ReaderKeyWizard wizard) => switch (wizard.state) {
  WizardStuck(:final why) => why,
  _ => null,
};

/// The test being emulated.
ReaderKeyTest _testing(ReaderKeyWizard wizard) {
  final state = wizard.state;
  expect(state, isA<WizardTesting>());
  return (state as WizardTesting).test;
}

Future<void> _capture(ReaderKeyWizard wizard) async {
  await wizard.startCapture();
  expect(wizard.state, isA<WizardCapturing>());
  await wizard.finishCapture();
  await wizard.startTesting();
}

/// A crack that waits on [hold] while it is set.
class _HeldCrack extends FakeReaderCrack {
  Completer<void>? hold;

  @override
  Future<PairResult> pairKey(
    int uid,
    ReaderAttempt attempt,
    List<ReaderAttempt> partners,
  ) async {
    await hold?.future;
    return super.pairKey(uid, attempt, partners);
  }
}

/// Counts the cracks of tries sent live, by their nonces: [liveFailed] gives
/// them an `nt` from 0x50000.
class _LiveCracks extends FakeReaderCrack {
  int live = 0;

  @override
  Future<PairResult> pairKey(
    int uid,
    ReaderAttempt attempt,
    List<ReaderAttempt> partners,
  ) {
    if (attempt.nt >> 16 == 0x5) live++;
    return super.pairKey(uid, attempt, partners);
  }
}

/// What a capture has followed so far, when it follows one.
LiveCaptureView? _live(ReaderKeyWizard wizard) => switch (wizard.state) {
  WizardCapturing(:final live) => live,
  _ => null,
};

/// What the reader has made of the test's keys, when it is followed.
Map<ReaderSlot, ReaderKeyVerdict>? _verdicts(ReaderKeyWizard wizard) =>
    (wizard.state as WizardTesting).verdicts;

/// The keys of the test after this one, should it not open.
Map<ReaderSlot, String>? _next(ReaderKeyWizard wizard) =>
    (wizard.state as WizardTesting).next;

/// A reader trying keys 1, 2 and 3 on sector 0 once each, as sent live.
String _livePass() => [
  for (final id in [1, 2, 3]) liveFailed(id),
].join('\n');

void main() {
  group('a capture followed live', () {
    Future<(FakeDevice, ReaderKeyWizard)> capturing({
      bool streams = true,
      FakeReaderCrack? recoverer,
    }) async {
      final device = FakeDevice()
        ..streams = streams
        ..onStop = _reader(threeKeys(), [_auth(0, 'A', failed: 6)]);
      final wizard = _wizard(device, recoverer: recoverer);
      await wizard.startCapture();
      return (device, wizard);
    }

    testWidgets('stops by itself once every key the reader tried is in and '
        'nothing new comes', (tester) async {
      final (device, wizard) = await capturing();
      expect(device.liveAsked, isTrue);

      device.pushLive(_livePass());
      await tester.pump();
      expect(_live(wizard)?.tries, {(0, MfcKeyType.a): 3});
      expect(_live(wizard)?.complete, isFalse);

      device.pushLive(_livePass());
      await tester.pump();
      expect(_live(wizard)?.keys.map((k) => k.key), [
        keyHex(1),
        keyHex(2),
        keyHex(3),
      ]);
      expect(_live(wizard)?.complete, isTrue);

      await tester.pump(
        ReaderKeyWizard.liveSettle - const Duration(milliseconds: 1),
      );
      expect(device.stops, 0);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(device.stops, 1);
      final captured = wizard.state as WizardCaptured;
      expect(captured.byItself, isTrue);
      expect(captured.elapsed, const Duration(seconds: 2));
      expect(captured.live?.keys, hasLength(3));
      expect(captured.live?.readerAfter, Duration.zero);
    });

    testWidgets('the reader going round again does not hold the stop off, '
        'a key not seen before does', (tester) async {
      final (device, wizard) = await capturing();
      device
        ..pushLive(_livePass())
        ..pushLive(_livePass());
      await tester.pump();

      await tester.pump(const Duration(milliseconds: 1500));
      device.pushLive(liveFailed(5));
      await tester.pump();
      expect(_live(wizard)?.complete, isFalse);
      await tester.pump(const Duration(seconds: 3));
      expect(device.stops, 0, reason: 'a try no key opens');

      device.pushLive(liveFailed(5));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1500));
      device.pushLive(_livePass());
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(device.stops, 1, reason: 'going round is not news');
    });

    testWidgets('a sector key not seen before holds the stop off, even with '
        'every key in', (tester) async {
      final (device, wizard) = await capturing();
      device
        ..pushLive(_livePass())
        ..pushLive(_livePass());
      await tester.pump(const Duration(milliseconds: 1500));

      device.pushLive('Sec 1 key A ok');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(_live(wizard)?.complete, isTrue);
      expect(device.stops, 0);

      await tester.pump(ReaderKeyWizard.liveSettle);
      await tester.pump();
      expect(device.stops, 1);
    });

    testWidgets('the auths sent as the stop closes the app are left to the '
        "round's log", (tester) async {
      final recoverer = _LiveCracks();
      final (device, wizard) = await capturing(recoverer: recoverer);
      device.drainOnStop = _livePass();

      await wizard.finishCapture();
      await tester.pump();

      expect(wizard.state, isA<WizardCaptured>());
      expect(recoverer.live, 0);
    });

    testWidgets('auths made as it starts count, and a reader done by then '
        'is stopped once it is under way', (tester) async {
      final device = FakeDevice()
        ..streams = true
        ..holdLog = Completer()
        ..onStop = _reader(threeKeys(), [_auth(0, 'A', failed: 6)]);
      final wizard = _wizard(device);
      final starting = wizard.startCapture();
      await tester.pump();
      device
        ..pushLive(_livePass())
        ..pushLive(_livePass());
      await tester.pump(ReaderKeyWizard.readerQuietAfter);
      expect(device.stops, 0);

      device.holdLog!.complete();
      await starting;
      expect(_live(wizard)?.tries, {(0, MfcKeyType.a): 6});
      expect(_live(wizard)?.quiet, isFalse);

      await tester.pump(ReaderKeyWizard.liveSettle);
      await tester.pump();
      expect(device.stops, 1);
    });

    testWidgets("the keys found live open the round's log without a crack", (
      tester,
    ) async {
      final recoverer = _LiveCracks();
      final (device, wizard) = await capturing(recoverer: recoverer);
      device
        ..pushLive(_livePass())
        ..pushLive(_livePass());
      await tester.pump();
      final cracked = recoverer.attacked;

      await wizard.finishCapture();

      expect(wizard.state, isA<WizardCaptured>());
      expect(recoverer.attacked, cracked);
    });

    testWidgets('a reader saying nothing for a while is said to be quiet, '
        'until it does', (tester) async {
      final (device, wizard) = await capturing();

      await tester.pump(
        ReaderKeyWizard.readerQuietAfter - const Duration(milliseconds: 1),
      );
      expect(_live(wizard)?.quiet, isFalse);
      await tester.pump(const Duration(milliseconds: 1));
      expect(_live(wizard)?.quiet, isTrue);

      device.pushLive('Sec 0 key A ok');
      await tester.pump();
      expect(_live(wizard)?.quiet, isFalse);
      expect(_live(wizard)?.readerAfter, ReaderKeyWizard.readerQuietAfter);
      expect(device.stops, 0);
      await wizard.finishCapture();
    });

    testWidgets('on firmware before it, is ended by hand', (tester) async {
      final (device, wizard) = await capturing(streams: false);

      expect(wizard.state, isA<WizardCapturing>());
      expect(_live(wizard), isNull);
      device.pushLive(_livePass());
      await tester.pump(const Duration(seconds: 30));
      expect(device.stops, 0);
      expect(
        (wizard.state as WizardCapturing).elapsed,
        const Duration(seconds: 30),
      );

      await wizard.finishCapture();
      final captured = wizard.state as WizardCaptured;
      expect(captured.byItself, isFalse);
      expect(captured.live, isNull);
      expect(captured.elapsed, const Duration(seconds: 30));
      await tester.pump(const Duration(seconds: 5));
      expect(
        (wizard.state as WizardCaptured).elapsed,
        const Duration(seconds: 30),
        reason: 'the clock stops with the capture',
      );
    });

    testWidgets('a crack failing leaves it to be ended by hand', (
      tester,
    ) async {
      final (device, wizard) = await capturing(
        recoverer: FakeReaderCrack(
          onAttack: (_) => throw StateError('no engine'),
        ),
      );

      device
        ..pushLive(_livePass())
        ..pushLive(_livePass());
      await tester.pump();

      expect(wizard.state, isA<WizardCapturing>());
      expect(_live(wizard), isNull);
      await tester.pump(const Duration(seconds: 30));
      expect(device.stops, 0);
      await wizard.finishCapture();
    });

    // testWidgets fails a test that leaves a timer pending.
    testWidgets('refused the log, leaves nothing of it running', (
      tester,
    ) async {
      final device = FakeDevice()
        ..streams = true
        ..refuseLog = true;
      final wizard = _wizard(device);

      await wizard.startCapture();

      expect(_error(wizard), ReaderKeyWizardError.firmware);
    });

    testWidgets("a test round is followed: what the reader made of each key, "
        'an accepted one staying so', (tester) async {
      final (device, wizard) = await capturing();
      await wizard.finishCapture();
      await wizard.startTesting();
      expect(device.liveAsked, isTrue);
      expect(_verdicts(wizard), isEmpty);

      device.pushLive(liveFailed(1));
      expect(_verdicts(wizard), {(0, MfcKeyType.a): ReaderKeyVerdict.refused});

      device.pushLive(
        'Sec 0 key A ok\n${liveFailed(2)}\nSec 14 key B nested_failed',
      );
      const both = {
        (0, MfcKeyType.a): ReaderKeyVerdict.accepted,
        (14, MfcKeyType.b): ReaderKeyVerdict.refused,
      };
      expect(_verdicts(wizard), both);

      await wizard.answer(opened: true);
      expect((wizard.state as WizardOpened).verdicts, both);
    });

    testWidgets('a reader going round again redraws nothing', (tester) async {
      final (device, wizard) = await capturing();
      await wizard.finishCapture();
      await wizard.startTesting();
      device.pushLive(
        'Sec 0 key A ok\n${liveFailed(1)}\nSec 14 key B nested_failed',
      );
      var told = 0;
      wizard.addListener(() => told++);

      device.pushLive(
        '${liveFailed(2)}\nSec 0 key A ok\nSec 14 key B nested_failed',
      );
      expect(told, 0);

      device.pushLive('Sec 14 key B ok');
      expect(told, 1);
      expect(_verdicts(wizard), {
        (0, MfcKeyType.a): ReaderKeyVerdict.accepted,
        (14, MfcKeyType.b): ReaderKeyVerdict.accepted,
      });
      await wizard.answer(opened: false);
    });

    testWidgets('the auths the app sends as a test stops count', (
      tester,
    ) async {
      final (device, wizard) = await capturing();
      await wizard.finishCapture();
      await wizard.startTesting();
      device
        ..pushLive(liveFailed(1))
        ..drainOnStop = 'Sec 0 key A ok';

      await wizard.answer(opened: true);

      expect((wizard.state as WizardOpened).verdicts, {
        (0, MfcKeyType.a): ReaderKeyVerdict.accepted,
      });
    });

    testWidgets('the reader is found at its first auth, not once its key is '
        'cracked', (tester) async {
      final crack = _HeldCrack()..hold = Completer();
      final (device, wizard) = await capturing(recoverer: crack);

      device.pushLive('${liveFailed(1)}\n${liveFailed(2)}');
      await tester.pump(const Duration(seconds: 1));
      expect(_live(wizard)?.tries, {(0, MfcKeyType.a): 2});
      expect(_live(wizard)?.readerAfter, Duration.zero);

      crack.hold!.complete();
      await tester.pump();
      await wizard.finishCapture();
    });

    testWidgets('counts as to crack only the sector keys the reader failed '
        'with', (tester) async {
      final (device, wizard) = await capturing();

      device.pushLive(
        '${liveFailed(1)}\nSec 1 key A ok\nSec 14 key B nested_failed',
      );
      await tester.pump();

      expect(_live(wizard)?.tries.keys, hasLength(3));
      expect(_live(wizard)?.cracking, {(0, MfcKeyType.a)});
      await wizard.finishCapture();
    });

    testWidgets('a test says which keys follow, by how far the reader got', (
      tester,
    ) async {
      final device = FakeDevice()
        ..streams = true
        ..onStop = _reader(
          [line(9, 9, uid: _cuid), ...threeKeys(sector: 14)],
          [_auth(0, 'A', failed: 2), _auth(14, 'A', failed: 6)],
        );
      final wizard = _wizard(device, deeper: true);
      await _capture(wizard);
      final a0 = (0, MfcKeyType.a);
      final a14 = (14, MfcKeyType.a);
      expect(_testing(wizard).keys, {a0: keyHex(9), a14: keyHex(3)});
      expect(_next(wizard), {
        a0: keyHex(9),
        a14: keyHex(2),
      }, reason: 'through both, before any auth');

      device.pushLive(liveFailed(1));
      expect(_next(wizard), {
        a0: _ff,
        a14: keyHex(3),
      }, reason: 'refused at 0A: every test of its one key would be');

      device.pushLive('Sec 14 key A ok');
      expect(_next(wizard), {a0: keyHex(9), a14: keyHex(2)});
      await wizard.finishCapture();
    });
  });

  test('a capture emulates a blank card, and the first test follows with the '
      'key the reader tried last', () async {
    final device = FakeDevice()
      ..onStop = _reader(threeKeys(), [_auth(0, 'A', failed: 6)]);
    final wizard = _wizard(device);

    await wizard.startCapture();
    expect(device.emulating, '/ext/nfc/.reader_keys/11111111.nfc');
    expect(device.emulated(0), _ff);
    expect(device.emulated(0, MfcKeyType.b), _ff);
    await wizard.finishCapture();
    expect(wizard.state, isA<WizardCaptured>());
    expect(device.starts, 1, reason: 'the tests wait for the user');
    await wizard.startTesting();

    expect(wizard.slots.single.slot, (0, MfcKeyType.a));
    expect(wizard.slots.single.keys, [keyHex(3), keyHex(2), keyHex(1)]);
    expect(wizard.slots.single.candidates, [
      keyHex(3),
      keyHex(2),
      keyHex(1),
    ], reason: 'no blank key unless testing deeper');
    final test = _testing(wizard);
    expect(test.number, 1);
    expect(test.keys, {(0, MfcKeyType.a): keyHex(3)});
    expect(device.emulated(0), keyHex(3));
  });

  test('a test after which none is left says so', () async {
    final device = FakeDevice()
      ..onStop = _reader(threeKeys(), [_auth(0, 'A', failed: 6)]);
    final wizard = _wizard(device);
    await _capture(wizard);
    expect(_verdicts(wizard), isNull, reason: 'firmware that does not say');
    expect(_next(wizard), {(0, MfcKeyType.a): keyHex(2)});

    device.onStop = _reader([], [_auth(0, 'A', ok: 1)]);
    await wizard.answer(opened: false);
    expect(_next(wizard), {(0, MfcKeyType.a): keyHex(1)});
    await wizard.answer(opened: false);

    expect(_testing(wizard).number, 3);
    expect(_next(wizard), isNull, reason: "the capture met the blank card's");
  });

  test(
    'answers make the history; a repeat or a missed reader do not',
    () async {
      final device = FakeDevice()
        ..onStop = _reader(threeKeys(), [_auth(0, 'A', failed: 6)]);
      final wizard = _wizard(device);
      await _capture(wizard);

      device.onStop = _reader(const [], const []);
      await wizard.answer(opened: false);
      expect((wizard.state as WizardTesting).readerMissed, isTrue);
      expect(wizard.history, isEmpty);

      device.onStop = _reader([], [_auth(0, 'A', ok: 1)]);
      await wizard.repeatTest();
      expect(_testing(wizard).number, 1);
      expect(device.emulated(0), keyHex(3));
      expect(device.starts, 4);
      expect(wizard.testsRun, 1);
      expect(wizard.history, isEmpty);

      await wizard.answer(opened: false);
      await wizard.answer(opened: true);
      expect(wizard.state, isA<WizardOpened>());
      expect(
        [
          for (final (:test, :opened, reached: _) in wizard.history)
            (test.number, opened),
        ],
        [(1, false), (2, true)],
      );

      await wizard.repeatTest();
      expect(wizard.state, isA<WizardOpened>(), reason: 'nothing to repeat');
    },
  );

  test('a repeat whose stop failed, retried and answered, goes on', () async {
    final device = FakeDevice()
      ..onStop = _reader(threeKeys(), [_auth(0, 'A', failed: 6)]);
    final wizard = _wizard(device);
    await _capture(wizard);
    device
      ..onStop = _reader([], [_auth(0, 'A', ok: 1)])
      ..stopUnanswered = true;

    await wizard.repeatTest();
    expect(_error(wizard), ReaderKeyWizardError.stopUnconfirmed);
    device.stopUnanswered = false;
    await wizard.retry();
    expect(_testing(wizard).number, 1);

    await wizard.answer(opened: false);
    expect(_testing(wizard).number, 2);
  });

  testWidgets('a sector the card lacks, tried live, leaves the next test be', (
    tester,
  ) async {
    final device = FakeDevice()
      ..streams = true
      ..onStop = _reader(threeKeys(), [_auth(0, 'A', failed: 6)]);
    final wizard = _wizard(device);
    await _capture(wizard);

    device.pushLive('Sec 0 key A ok\nSec 40 key A ok');

    expect(_verdicts(wizard), hasLength(2));
    expect(_next(wizard), {(0, MfcKeyType.a): keyHex(2)});
    await wizard.finishCapture();
  });

  test(
    'each "did not open" emulates the next key, until none is left',
    () async {
      // Sector 2 opens with the blank card's key: no part of a test.
      final device = FakeDevice()
        ..onStop = _reader(threeKeys(), [
          _auth(0, 'A', failed: 6),
          _auth(2, 'A', ok: 1),
        ]);
      final wizard = _wizard(device);
      await _capture(wizard);

      device.onStop = _reader([], [_auth(0, 'A', ok: 1), _auth(2, 'A', ok: 1)]);
      for (final (number, key) in [(2, keyHex(2)), (3, keyHex(1))]) {
        await wizard.answer(opened: false);
        expect(_testing(wizard).number, number);
        expect(device.emulated(0), key);
      }
      await wizard.answer(opened: false);

      expect(_stuck(wizard), ReaderKeyStuck.allTested);
      expect(wizard.testsRun, 3);
      expect(device.emulating, isNull);
    },
  );

  test('"it opened" stops there with the keys in the dump, and the save '
      'writes them', () async {
    final device = FakeDevice()
      ..onStop = _reader(threeKeys(), [_auth(0, 'A', failed: 6)]);
    final wizard = _wizard(device);
    await _capture(wizard);
    device.onStop = _reader([], [_auth(0, 'A', ok: 1)]);

    await wizard.answer(opened: true);

    final state = wizard.state;
    expect(state, isA<WizardOpened>());
    expect((state as WizardOpened).test.keys, {(0, MfcKeyType.a): keyHex(3)});
    expect(state.more, isTrue);
    expect(device.emulating, isNull);
    expect(wizard.savedTo(state.test), isNull);
    expect(await wizard.save('/ext/nfc/door.nfc', state), ReaderKeySave.saved);
    expect(wizard.savedTo(state.test), '/ext/nfc/door.nfc');
    expect(
      MfcDump.parse(device.files['/ext/nfc/door.nfc']!).keyOf(0, MfcKeyType.a),
      keyHex(3),
    );
  });

  test('keep testing after one opened with no auth goes on to the next, '
      'not the same again', () async {
    final device = FakeDevice()
      ..onStop = _reader(threeKeys(), [_auth(0, 'A', failed: 6)]);
    final wizard = _wizard(device);
    await _capture(wizard);
    device.onStop = _reader([], []);
    await wizard.answer(opened: true);
    expect(wizard.state, isA<WizardOpened>());

    await wizard.keepTesting();

    expect(_testing(wizard).number, 2);
    expect(device.emulated(0), keyHex(2));
  });

  test('keep testing until none is left goes back to the one that opened, '
      'for Save', () async {
    final device = FakeDevice()
      ..onStop = _reader(threeKeys(), [_auth(0, 'A', failed: 6)]);
    final wizard = _wizard(device);
    await _capture(wizard);
    device.onStop = _reader([], [_auth(0, 'A', ok: 1)]);
    await wizard.answer(opened: true);

    await wizard.keepTesting();
    await wizard.answer(opened: false);
    await wizard.answer(opened: false);

    final state = wizard.state;
    expect(state, isA<WizardOpened>());
    expect((state as WizardOpened).more, isFalse);
    expect(state.test.number, 1);
    expect(state.dump.keyOf(0, MfcKeyType.a), keyHex(3));
    expect(wizard.testsRun, 3);
  });

  test('keep testing after one opened goes on to the next, the opened card '
      'kept to be saved', () async {
    final device = FakeDevice()
      ..onStop = _reader(threeKeys(), [_auth(0, 'A', failed: 6)]);
    final wizard = _wizard(device);
    await _capture(wizard);
    device.onStop = _reader([], [_auth(0, 'A', ok: 1)]);
    await wizard.answer(opened: true);
    final opened = wizard.state as WizardOpened;

    await wizard.keepTesting();

    expect(_testing(wizard).number, 2);
    expect(device.emulated(0), keyHex(2));
    expect(opened.dump.keyOf(0, MfcKeyType.a), keyHex(3));
  });

  test('every key filter a round builds is let go', () async {
    final made = <FakeReaderKeys>[];
    final device = FakeDevice()
      ..onStop = _reader(threeKeys(), [_auth(0, 'A', failed: 6)]);
    final wizard = ReaderKeyWizard(
      device: device,
      identity: MfcIdentity.generated(uid: _uid),
      recoverer: FakeReaderCrack(),
      filterOver: (keys) {
        final filter = FakeReaderKeys(keys);
        made.add(filter);
        return filter;
      },
    );
    addTearDown(wizard.dispose);
    await _capture(wizard);
    device.onStop = _reader(
      [line(1, 2, uid: _cuid)],
      [_auth(0, 'A', ok: 1, failed: 2)],
    );

    await wizard.answer(opened: false);

    expect(made, isNotEmpty);
    expect(made.where((f) => !f.disposed), isEmpty);
  });

  test('keys already found open their nonces without an attack', () async {
    final recoverer = FakeReaderCrack();
    final device = FakeDevice()
      ..onStop = _reader(threeKeys(), [_auth(0, 'A', failed: 6)]);
    final wizard = _wizard(device, recoverer: recoverer);
    await _capture(wizard);
    final attacked = recoverer.attacked;

    device.onStop = _reader(
      [line(1, 2, uid: _cuid)],
      [_auth(0, 'A', ok: 1, failed: 2)],
    );
    await wizard.answer(opened: false);

    expect(recoverer.attacked, attacked);
    expect(_testing(wizard).number, 2);
  });

  test('testing deeper, a sector the reader reaches only under one key is '
      'tested after the combinations the reader met already', () async {
    // Sector 14 first, then sector 0 with three keys; under key 1 the reader
    // goes on to sector 1.
    final device = FakeDevice()
      ..onStop = _reader(
        [..._oneKey(9, sector: 14), ...threeKeys()],
        [_auth(0, 'A', failed: 6), _auth(14, 'A', failed: 2)],
      );
    final wizard = _wizard(device, deeper: true);
    await _capture(wizard);
    expect(_testing(wizard).keys, {
      (0, MfcKeyType.a): keyHex(3),
      (14, MfcKeyType.a): keyHex(9),
    });

    device.onStop = _reader([], [_auth(0, 'A', ok: 1), _auth(14, 'A', ok: 1)]);
    for (final keys in [(keyHex(2), keyHex(9)), (keyHex(1), keyHex(9))]) {
      await wizard.answer(opened: false);
      expect((device.emulated(0), device.emulated(14)), keys);
    }

    device.onStop = _reader(_oneKey(5, sector: 1), [
      _auth(0, 'A', ok: 1),
      _auth(1, 'A', failed: 2),
      _auth(14, 'A', ok: 1),
    ]);
    await wizard.answer(opened: false);

    final test = _testing(wizard);
    expect(test.number, 4);
    expect(test.keys, {
      (0, MfcKeyType.a): keyHex(1),
      (1, MfcKeyType.a): keyHex(5),
      (14, MfcKeyType.a): keyHex(9),
    }, reason: 'keys 3 and 2 never took the reader to sector 1');
  });

  test('testing deeper, a test the reader stopped in at one sector leaves '
      "that sector at the blank card's key next", () async {
    final device = FakeDevice()
      ..onStop = _reader(
        [..._oneKey(9, sector: 14), ...threeKeys()],
        [_auth(0, 'A', failed: 6), _auth(14, 'A', failed: 2)],
      );
    final wizard = _wizard(device, deeper: true);
    await _capture(wizard);

    // Sector 14 opened, and the reader never went on to sector 0.
    device.onStop = _reader([], [_auth(14, 'A', ok: 1)]);
    await wizard.answer(opened: false);

    expect(_testing(wizard).keys, {
      (0, MfcKeyType.a): keyHex(3),
      (14, MfcKeyType.a): _ff,
    });
    expect(device.emulated(14), _ff);
  });

  group('testing deeper', () {
    // Under key 3 the reader goes on to sector 1, refusing the blank key
    // there for key 5, which no capture saw.
    void onToSector1(FakeDevice device) => device.onStop = _reader(
      _oneKey(5, sector: 1),
      [_auth(0, 'A', ok: 1), _auth(1, 'A', failed: 2)],
    );

    test(
      "is off: only the captures' keys are tested, and none blank",
      () async {
        final device = FakeDevice()
          ..onStop = _reader(
            [...threeKeys(), ..._oneKey(9, sector: 14)],
            [_auth(0, 'A', failed: 6), _auth(14, 'A', failed: 2)],
          );
        final wizard = _wizard(device);
        await _capture(wizard);
        expect(wizard.deeper, isFalse);
        onToSector1(device);
        await wizard.answer(opened: false);

        expect(_testing(wizard).keys, {
          (0, MfcKeyType.a): keyHex(2),
          (14, MfcKeyType.a): keyHex(9),
        });
        expect(wizard.slots.map((s) => s.slot), [
          (0, MfcKeyType.a),
          (14, MfcKeyType.a),
        ]);
        device.onStop = _reader([], [_auth(0, 'A', failed: 1)]);
        await wizard.answer(opened: false);
        expect(_testing(wizard).keys[(0, MfcKeyType.a)], keyHex(1));
        // Deeper, sector 0 left blank would follow.
        expect(_next(wizard), isNull, reason: 'no blank key follows');
        await wizard.answer(opened: false);

        expect(_stuck(wizard), ReaderKeyStuck.allTested);
        expect(wizard.testsRun, 3);
      },
    );

    test(
      'goes on where the tests ran out, with what the tests found',
      () async {
        final device = FakeDevice()
          ..onStop = _reader(threeKeys(), [_auth(0, 'A', failed: 6)]);
        final wizard = _wizard(device);
        await _capture(wizard);
        onToSector1(device);
        await wizard.answer(opened: false);
        device.onStop = _reader([], [_auth(0, 'A', failed: 1)]);
        await wizard.testDeeper();
        expect(wizard.deeper, isFalse, reason: 'not while testing');
        for (var i = 0; i < 2; i++) {
          expect(wizard.canTestDeeper, isFalse, reason: 'still testing');
          await wizard.answer(opened: false);
        }
        expect(wizard.canTestDeeper, isTrue);

        await wizard.testDeeper();

        expect(wizard.deeper, isTrue);
        expect(wizard.canTestDeeper, isFalse);
        final test = _testing(wizard);
        expect(test.number, 4);
        expect(test.keys, {
          (0, MfcKeyType.a): keyHex(3),
          (1, MfcKeyType.a): keyHex(5),
        });
      },
    );

    test(
      'after a test that opened, takes no blank key and skips its keys',
      () async {
        final device = FakeDevice()
          ..onStop = _reader(threeKeys(), [_auth(0, 'A', failed: 6)]);
        final wizard = _wizard(device);
        await _capture(wizard);
        onToSector1(device);
        await wizard.answer(opened: false);
        device.onStop = _reader([], [_auth(0, 'A', failed: 1)]);
        await wizard.answer(opened: false);
        // Opened with no auth made: no round stands for test 3's keys.
        device.onStop = _reader([], []);
        await wizard.answer(opened: true);
        expect((wizard.state as WizardOpened).more, isFalse);
        expect(wizard.canTestDeeper, isTrue);

        device.onStop = _reader([], [
          _auth(0, 'A', ok: 1),
          _auth(1, 'A', failed: 1),
        ]);
        await wizard.testDeeper();
        expect(_testing(wizard).keys, {
          (0, MfcKeyType.a): keyHex(3),
          (1, MfcKeyType.a): keyHex(5),
        });
        await wizard.answer(opened: false);

        // Key 2 was refused at sector 0, and key 1 opened.
        final opened = wizard.state as WizardOpened;
        expect(opened.test.number, 3);
        expect(opened.more, isFalse);
        expect(wizard.canTestDeeper, isFalse);
      },
    );

    test('is not offered for the keys of a test that opened', () async {
      final device = FakeDevice()
        ..onStop = _reader(_oneKey(1), [_auth(0, 'A', failed: 2)]);
      final wizard = _wizard(device);
      await _capture(wizard);
      // Opened with no auth made: no round stands for its keys.
      device.onStop = _reader([], []);

      await wizard.answer(opened: true);

      expect((wizard.state as WizardOpened).more, isFalse);
      expect(wizard.canTestDeeper, isFalse);
    });

    test('on from the start, a run that opened tries no blank key', () async {
      final device = FakeDevice()
        ..onStop = _reader(
          [..._oneKey(1), ..._oneKey(9, sector: 14)],
          [_auth(0, 'A', failed: 2), _auth(14, 'A', failed: 2)],
        );
      final wizard = _wizard(device, deeper: true);
      await _capture(wizard);
      expect(_next(wizard), {
        (0, MfcKeyType.a): keyHex(1),
        (14, MfcKeyType.a): _ff,
      }, reason: 'none opened yet');
      device.onStop = _reader([], [
        _auth(0, 'A', ok: 1),
        _auth(14, 'A', ok: 1),
      ]);

      await wizard.answer(opened: true);

      expect((wizard.state as WizardOpened).more, isFalse);
    });
  });

  test("a test answered keeps what the reader made of each sector key it "
      'reached, at the key the card held', () async {
    final device = FakeDevice()
      ..onStop = _reader(threeKeys(), [_auth(0, 'A', failed: 6)]);
    final wizard = _wizard(device);
    await _capture(wizard);
    device.onStop = _reader(_oneKey(5, sector: 1), [
      _auth(0, 'A', ok: 1),
      _auth(1, 'A', failed: 2),
    ]);
    await wizard.answer(opened: false);
    device.onStop = _reader([], [_auth(0, 'A', ok: 1, failed: 1)]);
    await wizard.answer(opened: true);

    expect(
      [for (final tested in wizard.history) tested.reached],
      [
        {
          (0, MfcKeyType.a): (
            key: keyHex(3),
            verdict: ReaderKeyVerdict.accepted,
          ),
          (1, MfcKeyType.a): (key: _ff, verdict: ReaderKeyVerdict.refused),
        },
        {
          (0, MfcKeyType.a): (
            key: keyHex(2),
            verdict: ReaderKeyVerdict.accepted,
          ),
        },
      ],
    );
    expect(
      wizard.canTestDeeper,
      isFalse,
      reason: "Keep testing comes first: key 1 is the capture's too",
    );
  });

  test('a test the reader got to none of the keys of runs again', () async {
    final device = FakeDevice()
      ..onStop = _reader(threeKeys(), [
        _auth(0, 'A', failed: 6),
        _auth(2, 'A', ok: 1),
      ]);
    final wizard = _wizard(device);
    await _capture(wizard);

    device.onStop = _reader([], [_auth(2, 'A', ok: 1)]);
    await wizard.answer(opened: false);

    final state = wizard.state as WizardTesting;
    expect(state.readerMissed, isTrue);
    expect(state.test.number, 1);
  });

  test(
    'a round that got to no sector with keys stands for no combination',
    () async {
      final device = FakeDevice()..onStop = _reader([], [_auth(2, 'A', ok: 1)]);
      final wizard = _wizard(device);
      await _capture(wizard);
      expect(_stuck(wizard), ReaderKeyStuck.noKeys);

      device.onStop = _reader(_oneKey(1), [
        _auth(2, 'A', ok: 1),
        _auth(0, 'A', failed: 2),
      ]);
      await _capture(wizard);

      expect(_testing(wizard).keys, {(0, MfcKeyType.a): keyHex(1)});
    },
  );

  /// Testing seven keys on each of [sectors] sector keys: more tests than a
  /// run makes.
  Future<ReaderKeyWizard> manyTests({
    int sectors = 3,
    bool deeper = true,
  }) async {
    // Seven keys a sector, each tried twice: one line pairs one with the next.
    List<String> sevenKeys(int sector, int first) => [
      for (var i = 0; i < 7; i++)
        line(first + i, first + (i + 1) % 7, sector: sector, uid: _cuid),
    ];
    final device = FakeDevice()
      ..onStop = _reader(
        [for (var s = 0; s < sectors; s++) ...sevenKeys(s, 1 + 10 * s)],
        [for (var s = 0; s < sectors; s++) _auth(s, 'A', failed: 14)],
      );
    final wizard = _wizard(device, deeper: deeper);
    await _capture(wizard);
    device.onStop = _reader([], [
      for (var s = 0; s < sectors; s++) _auth(s, 'A', ok: 1),
    ]);
    return wizard;
  }

  test('the last test a run makes, opened, has none after it', () async {
    final wizard = await manyTests();
    for (
      var n = 0;
      n < readerKeyTestCap && wizard.testsRun < readerKeyTestCap;
      n++
    ) {
      await wizard.answer(opened: false);
    }
    expect(wizard.testsRun, readerKeyTestCap);

    await wizard.answer(opened: true);

    expect((wizard.state as WizardOpened).more, isFalse);
    expect(wizard.canTestDeeper, isFalse);
  });

  test(
    'testing deeper is not offered once a run made the most tests',
    () async {
      // More combinations of the capture's keys than a run makes.
      final wizard = await manyTests(sectors: 4, deeper: false);
      for (
        var n = 0;
        n < readerKeyTestCap && wizard.testsRun < readerKeyTestCap;
        n++
      ) {
        await wizard.answer(opened: false);
      }

      await wizard.answer(opened: true);

      expect((wizard.state as WizardOpened).more, isFalse);
      expect(wizard.canTestDeeper, isFalse);
    },
  );

  test('stops at the most tests a run makes, said apart from all tested', () async {
    final wizard = await manyTests();
    // Bounded: a run that never ends would spin in microtasks past the timeout.
    for (
      var n = 0;
      n < readerKeyTestCap + 4 && wizard.state is WizardTesting;
      n++
    ) {
      expect(
        _next(wizard) == null,
        wizard.testsRun == readerKeyTestCap,
        reason: 'test ${wizard.testsRun}: none follows the last allowed',
      );
      await wizard.answer(opened: false);
    }

    expect(_stuck(wizard), ReaderKeyStuck.tooMany);
    expect(wizard.testsRun, readerKeyTestCap);
    expect(wizard.canCapture, isFalse);
    await wizard.startCapture();
    expect(_stuck(wizard), ReaderKeyStuck.tooMany, reason: 'nothing to gain');
  });

  test('a test the reader made no auth to runs again, said', () async {
    final device = FakeDevice()
      ..onStop = _reader(threeKeys(), [_auth(0, 'A', failed: 6)]);
    final wizard = _wizard(device);
    await _capture(wizard);

    device.onStop = _reader([], []);
    await wizard.answer(opened: false);

    final state = wizard.state as WizardTesting;
    expect(state.readerMissed, isTrue);
    expect(state.test.number, 1);
    expect(device.emulated(0), keyHex(3));

    device.onStop = _reader([], [_auth(0, 'A', ok: 1)]);
    await wizard.answer(opened: false);
    final next = wizard.state as WizardTesting;
    expect(next.readerMissed, isFalse);
    expect(next.test.number, 2);
  });

  test('testing deeper, a sector reached only nested is tested with the keys '
      'of the others, each once', () async {
    final device = FakeDevice()
      ..onStop = _reader(_oneKey(1), [_auth(0, 'A', failed: 2)]);
    final wizard = _wizard(device, deeper: true);
    await _capture(wizard);
    expect(_testing(wizard).keys, {(0, MfcKeyType.a): keyHex(1)});

    device.onStop = _reader([], [
      _auth(0, 'A', ok: 1),
      _auth(14, 'B', nested: 2),
    ]);
    await wizard.answer(opened: false);

    expect(wizard.slots.last.nestedOnly, isTrue);
    expect(wizard.slots.last.keys, [keyHex(1)]);
    expect(_testing(wizard).keys, {
      (0, MfcKeyType.a): keyHex(1),
      (14, MfcKeyType.b): keyHex(1),
    });
    expect(device.emulated(14, MfcKeyType.b), keyHex(1));

    await wizard.answer(opened: false);
    expect(_stuck(wizard), ReaderKeyStuck.allTested);
  });

  test('testing deeper, a key the reader wrote to a sector reached only '
      'nested is tested first', () async {
    final device = FakeDevice()
      ..onStop = _reader(_oneKey(1), [_auth(0, 'A', failed: 2)]);
    final wizard = _wizard(device, deeper: true);
    await _capture(wizard);

    device.onStop = _readerWriting(wizard, 14, keyHex(7), [], [
      _auth(0, 'A', ok: 1),
      _auth(14, 'A', nested: 1),
    ]);
    await wizard.answer(opened: false);

    expect(wizard.slots.last.keys, [keyHex(7), keyHex(1)]);
    expect(_testing(wizard).keys[(14, MfcKeyType.a)], keyHex(7));
  });

  test(
    'a plain try at a sector also reached nested is not nested only',
    () async {
      final device = FakeDevice()
        ..onStop = _reader([], [
          _auth(0, 'A', ok: 1),
          _auth(14, 'B', nested: 1),
          _auth(14, 'A', nested: 2),
          _auth(15, 'A', nested: 2, failed: 1),
        ]);
      final wizard = _wizard(device);

      await _capture(wizard);

      expect(wizard.slots.map((s) => (s.slot, s.nestedOnly)), [
        ((0, MfcKeyType.a), false),
        ((14, MfcKeyType.a), true),
        ((14, MfcKeyType.b), true),
        ((15, MfcKeyType.a), false),
      ], reason: 'by sector, key A before B; a plain try at 15 logged nonces');
    },
  );

  test('testing deeper, keys a later round finds go after those found '
      'before, last tried first among them', () async {
    final device = FakeDevice()
      ..onStop = _reader(_oneKey(1), [_auth(0, 'A', failed: 2)]);
    final wizard = _wizard(device, deeper: true);
    await _capture(wizard);

    device.onStop = _reader(
      [line(2, 3, uid: _cuid), line(2, 3, uid: _cuid)],
      [_auth(0, 'A', ok: 1, failed: 4)],
    );
    await wizard.answer(opened: false);

    expect(wizard.slots.single.keys, [keyHex(1), keyHex(3), keyHex(2)]);
    expect(_testing(wizard).keys, {(0, MfcKeyType.a): keyHex(3)});
  });

  test(
    'capturing again starts from a blank card and keeps what was learnt',
    () async {
      final device = FakeDevice()
        ..onStop = _reader(_oneKey(1), [_auth(0, 'A', failed: 2)]);
      final wizard = _wizard(device);
      await _capture(wizard);
      device.onStop = _reader([], [_auth(0, 'A', ok: 1)]);
      await wizard.answer(opened: false);
      expect(_stuck(wizard), ReaderKeyStuck.allTested);

      device.onStop = _reader(_oneKey(2), [_auth(0, 'A', failed: 2)]);
      await wizard.startCapture();
      expect(device.emulated(0), _ff);
      await wizard.finishCapture();
      await wizard.startTesting();

      expect(wizard.slots.single.keys, [keyHex(1), keyHex(2)]);
      expect(_testing(wizard).keys, {(0, MfcKeyType.a): keyHex(2)});
    },
  );

  test('testing deeper, two sector keys of two keys each are tested in '
      'turn, the later sector turning fastest, and only then each left blank', () async {
    final device = FakeDevice()
      ..onStop = _reader(
        [
          line(1, 2, uid: _cuid),
          line(2, 1, uid: _cuid),
          line(3, 4, sector: 14, uid: _cuid),
          line(4, 3, sector: 14, uid: _cuid),
        ],
        [_auth(0, 'A', failed: 4), _auth(14, 'A', failed: 4)],
      );
    final wizard = _wizard(device, deeper: true);
    await _capture(wizard);

    device.onStop = _reader([], [_auth(0, 'A', ok: 1), _auth(14, 'A', ok: 1)]);
    final tested = <(String?, String?)>[];
    // Bounded: a run that never ends would spin in microtasks past the timeout.
    while (wizard.state is WizardTesting && tested.length < 12) {
      tested.add((device.emulated(0), device.emulated(14)));
      await wizard.answer(opened: false);
    }

    expect(tested, [
      (keyHex(2), keyHex(4)),
      (keyHex(2), keyHex(3)),
      (keyHex(1), keyHex(4)),
      (keyHex(1), keyHex(3)),
      (keyHex(2), _ff),
      (keyHex(1), _ff),
      (_ff, keyHex(4)),
      (_ff, keyHex(3)),
    ], reason: 'all blank is what the capture met');
    expect(_stuck(wizard), ReaderKeyStuck.allTested);
  });

  test('no reader at the capture is said', () async {
    final device = FakeDevice()..onStop = _reader([], []);
    final wizard = _wizard(device);

    await _capture(wizard);

    expect(_stuck(wizard), ReaderKeyStuck.noReader);
    expect(wizard.slots, isEmpty);
  });

  test(
    'no reader at a capture again is said, though keys are left to test',
    () async {
      final device = FakeDevice()
        ..onStop = _reader(threeKeys(), [_auth(0, 'A', failed: 6)]);
      final wizard = _wizard(device);
      await _capture(wizard);
      device.onStop = _reader([], [_auth(0, 'A', ok: 1)]);
      await wizard.answer(opened: true);

      device.onStop = _reader([], []);
      await _capture(wizard);

      expect(_stuck(wizard), ReaderKeyStuck.noReader);
    },
  );

  test(
    'a reader whose keys were each tried once is said to have no keys yet',
    () async {
      final device = FakeDevice()
        ..onStop = _reader(
          [line(1, 2, uid: _cuid)],
          [_auth(0, 'A', failed: 2)],
        );
      final wizard = _wizard(device);

      await _capture(wizard);

      expect(_stuck(wizard), ReaderKeyStuck.noKeys);
      expect(wizard.slots.single.keys, isEmpty);
    },
  );

  test('cracks only this card, and only the last emulation', () async {
    final device = FakeDevice()
      ..files[pathNonceLog] = '${line(2, 2, uid: _cuid)}\n'
      ..onStop = _reader(
        [..._oneKey(1), line(3, 3, uid: 0x22222222)],
        [_auth(0, 'A', failed: 4)],
      );
    final wizard = _wizard(device);

    await _capture(wizard);

    expect(wizard.slots.single.keys, [keyHex(1)]);
  });

  test("nonce lines are read with the auths, another card's skipped", () {
    final parsed = parseReaderAuthLog(
      '${line(1, 2, uid: _cuid)}\n${line(3, 3, uid: 0x22222222)}\n'
      '${_auth(0, 'A', failed: 2)}\nEnd\n',
      cuid: _cuid,
    );

    expect(parsed?.nonces.single.uid, _cuid);
    expect(parsed?.auths.single.failed, 2);
    expect(parsed?.skipped, 1);
  });

  test('a sector past the card is left out', () async {
    final device = FakeDevice()
      ..onStop = _reader([], [_auth(20, 'A', failed: 1), _auth(0, 'A', ok: 1)]);
    final wizard = _wizard(device);

    await _capture(wizard);

    expect(wizard.slots.map((s) => s.sector), [0]);
  });

  test('a failed crack marks its own sector key, key B too', () async {
    final device = FakeDevice()
      ..onStop = _reader(
        [
          ..._oneKey(1),
          ..._oneKey(1),
          line(3, 3, sector: 1, keyType: 'B', uid: _cuid),
          line(3, 3, sector: 1, keyType: 'B', uid: _cuid),
        ],
        [_auth(0, 'A', failed: 4), _auth(1, 'B', failed: 4)],
      );
    final crack = FakeReaderCrack(
      onAttack: (n) => n == 1 ? throw StateError('engine crashed') : null,
    );
    final wizard = _wizard(device, recoverer: crack);

    await _capture(wizard);

    expect(wizard.slots.map((s) => (s.sector, s.keyType, s.crackFailed)), [
      (0, MfcKeyType.a, true),
      (1, MfcKeyType.b, false),
    ]);
    expect(wizard.slots.last.keys, [keyHex(3)]);
  });

  test("an emulation log of only another card's lines is said, not taken "
      'for no reader', () async {
    const other =
        'Sec 0 key A cuid 22222222 ok 1 failed 0 nested_failed 0\nEnd\n';
    final device = FakeDevice()
      ..onStop = (files) => files[pathEmulationLog] = other;
    final wizard = _wizard(device);

    await _capture(wizard);

    expect(_error(wizard), ReaderKeyWizardError.emulationLogUnreadable);
    expect(parseReaderAuthLog(other, cuid: _cuid)?.skipped, 1);
  });

  test('a count past an int skips its line', () {
    final parsed = parseReaderAuthLog(
      '${_auth(0, 'A', ok: 1)}\n'
      'Sec 1 key A cuid 11111111 ok 99999999999999999999 failed 0 '
      'nested_failed 0\nEnd\n',
      cuid: _cuid,
    );

    expect(parsed?.auths.map((a) => a.sector), [0]);
    expect(parsed?.skipped, 1);
  });

  test('a 7-byte card is matched by the cuid the firmware prints', () async {
    const uid = [0x04, 0xA1, 0xB2, 0xF3, 0xC4, 0xD5, 0xE6];
    const cuid = 0xF3C4D5E6;
    final device = FakeDevice()
      ..onStop = _reader(
        [line(1, 1, uid: cuid)],
        [_auth(0, 'A', failed: 2, cuid: cuid)],
      );
    final wizard = ReaderKeyWizard(
      device: device,
      identity: MfcIdentity.generated(uid: uid),
      recoverer: FakeReaderCrack(),
      filterOver: FakeReaderKeys.new,
    );
    addTearDown(wizard.dispose);

    await _capture(wizard);

    expect(wizard.dumpPath, endsWith('/04A1B2F3C4D5E6.nfc'));
    expect(wizard.slots.single.keys, [keyHex(1)]);
  });

  test('a key the reader wrote is kept, and tested first', () async {
    final device = FakeDevice();
    final wizard = _wizard(device);
    device.onStop = _readerWriting(
      wizard,
      1,
      keyHex(7),
      _oneKey(2, sector: 1),
      [_auth(1, 'A', failed: 2)],
    );

    await _capture(wizard);

    expect(wizard.slots.single.keys, [keyHex(7), keyHex(2)]);
    expect(_testing(wizard).keys, {(1, MfcKeyType.a): keyHex(7)});
    expect(device.files.containsKey(_shadowOf(wizard)), isFalse);
  });

  test(
    'what the reader wrote stays, and its shadow never outlives it',
    () async {
      final device = FakeDevice();
      final wizard = _wizard(device);
      device.files[_shadowOf(wizard)] = 'left from an earlier session';
      device.onStop = (files) {
        expect(
          files.containsKey(_shadowOf(wizard)),
          isFalse,
          reason: 'deleted at start',
        );
        files[_shadowOf(wizard)] = MfcDump.parse(files[wizard.dumpPath]!)
            .render()
            .replaceFirst(
              RegExp(r'Block 4: .*'),
              'Block 4: 44 44 44 44 44 44 44 44 44 44 44 44 44 44 44 44',
            );
        _reader(_oneKey(1), [_auth(0, 'A', failed: 2)])(files);
      };

      await _capture(wizard);

      final uploaded = MfcDump.parse(device.files[wizard.dumpPath]!);
      expect(uploaded.blocks[4], List.filled(16, 0x44));
      expect(uploaded.keyOf(0, MfcKeyType.a), keyHex(1));
      expect(device.files.containsKey(_shadowOf(wizard)), isFalse);
      expect(wizard.slots.single.keys, [
        keyHex(1),
      ], reason: 'a key the reader left as it was is none it wrote');
    },
  );

  test('a capture again that meets no reader says so, keys or none', () async {
    final device = FakeDevice()
      ..onStop = _reader(threeKeys(), [_auth(0, 'A', failed: 6)]);
    final wizard = _wizard(device);
    await wizard.startCapture();
    await wizard.finishCapture();
    expect(wizard.state, isA<WizardCaptured>());

    device.onStop = _reader(const [], const []);
    await wizard.startCapture();
    await wizard.finishCapture();

    expect(_stuck(wizard), ReaderKeyStuck.noReader);
    expect(wizard.slots.single.keys, hasLength(3), reason: 'kept');
  });

  test('testing deeper off, a key the reader writes in a test stays on the '
      'card, untested', () async {
    final device = FakeDevice()
      ..onStop = _reader(threeKeys(), [_auth(0, 'A', failed: 6)]);
    final wizard = _wizard(device);
    await _capture(wizard);
    device.onStop = _readerWriting(wizard, 1, keyHex(7), [], [
      _auth(0, 'A', failed: 1),
    ]);

    await wizard.answer(opened: false);

    expect(wizard.slots.map((s) => s.slot), [(0, MfcKeyType.a)]);
    expect(_testing(wizard).keys, {(0, MfcKeyType.a): keyHex(2)});
    expect(device.emulated(1), keyHex(7));
  });

  group('an emulation ended on the Flipper', () {
    FakeDevice device() =>
        FakeDevice()..onStop = _reader(threeKeys(), [_auth(0, 'A', failed: 6)]);

    test('by Back during a capture is Done there', () async {
      final d = device();
      final wizard = _wizard(d);
      await wizard.startCapture();

      d.endOnFlipper(EmulationEnd.closed);
      await pumpEventQueue();

      expect(wizard.state, isA<WizardCaptured>());
      expect((wizard.state as WizardCaptured).byItself, isFalse);
      expect(d.stops, 1);
    });

    test('by Back during a test leaves the answer to the user', () async {
      final d = device();
      final wizard = _wizard(d);
      await _capture(wizard);
      d.onStop = _reader([], [_auth(0, 'A', failed: 1)]);
      var told = 0;
      wizard.addListener(() => told++);

      d.endOnFlipper(EmulationEnd.closed);

      expect(told, 1);
      expect((wizard.state as WizardTesting).endedOnFlipper, isTrue);
      expect(_testing(wizard).number, 1);
      expect(d.stops, 1, reason: "the capture's alone");
      await wizard.answer(opened: false);
      expect(_testing(wizard).number, 2);
      expect((wizard.state as WizardTesting).endedOnFlipper, isFalse);
    });

    testWidgets('with the link fails a capture, and a retry captures again', (
      tester,
    ) async {
      final d = device();
      final wizard = _wizard(d);
      await wizard.startCapture();

      d.endOnFlipper(EmulationEnd.linkLost);
      expect(_error(wizard), ReaderKeyWizardError.linkLost);
      await tester.pump();
      expect(d.stops, 1, reason: 'the run let go');

      await wizard.retry();
      expect(wizard.state, isA<WizardCapturing>());
      expect(d.starts, 2);
      await wizard.finishCapture();
    });

    // testWidgets fails a test that leaves a timer pending.
    testWidgets('with the link leaves nothing of the round running', (
      tester,
    ) async {
      final d = device()..streams = true;
      final wizard = _wizard(d);
      await wizard.startCapture();
      d.pushLive(_livePass());
      await tester.pump();

      d.endOnFlipper(EmulationEnd.linkLost);

      expect(_error(wizard), ReaderKeyWizardError.linkLost);
    });

    test('with the link fails a test, and a retry runs it again', () async {
      final d = device();
      final wizard = _wizard(d);
      await _capture(wizard);

      d.endOnFlipper(EmulationEnd.linkLost);
      expect(_error(wizard), ReaderKeyWizardError.linkLost);
      await pumpEventQueue();

      await wizard.retry();
      expect(_testing(wizard).number, 1);
      expect(d.starts, 3);
    });

    test('once the round is stopping changes nothing', () async {
      final d = device();
      final wizard = _wizard(d);
      await wizard.startCapture();
      d.holdStop = Completer();
      final finishing = wizard.finishCapture();
      await pumpEventQueue();
      expect(wizard.state, isA<WizardBusy>());

      d
        ..endOnFlipper(EmulationEnd.linkLost)
        ..endOnFlipper(EmulationEnd.closed);
      d.holdStop!.complete();
      await finishing;
      await pumpEventQueue();

      expect(wizard.state, isA<WizardCaptured>());
      expect(d.stops, 1);
    });

    test('by Back while a test starts is said once it is under way', () async {
      final d = device();
      final wizard = _wizard(d);
      await wizard.startCapture();
      await wizard.finishCapture();
      d.holdLog = Completer();
      final starting = wizard.startTesting();
      await pumpEventQueue();
      expect(wizard.state, isA<WizardBusy>());

      d.endOnFlipper(EmulationEnd.closed);
      d.holdLog!.complete();
      await starting;

      expect((wizard.state as WizardTesting).endedOnFlipper, isTrue);
    });

    test(
      'by Back while a capture starts is Done once it is under way',
      () async {
        final d = device()..holdLog = Completer();
        final wizard = _wizard(d);
        final starting = wizard.startCapture();
        await pumpEventQueue();

        d.endOnFlipper(EmulationEnd.closed);
        d.holdLog!.complete();
        await starting;
        await pumpEventQueue();

        expect(wizard.state, isA<WizardCaptured>());
        expect(d.stops, 1);
      },
    );

    test("by Back while a start fails is not the next round's", () async {
      final d = device();
      final wizard = _wizard(d);
      await wizard.startCapture();
      await wizard.finishCapture();
      d
        ..holdLog = Completer()
        ..logThrows = StateError('the app closed');
      final starting = wizard.startTesting();
      await pumpEventQueue();

      d.endOnFlipper(EmulationEnd.closed);
      d.holdLog!.complete();
      await starting;
      expect(_error(wizard), ReaderKeyWizardError.emulate);
      d
        ..holdLog = null
        ..logThrows = null;
      await wizard.retry();

      expect((wizard.state as WizardTesting).endedOnFlipper, isFalse);
    });

    test('with the link while a test starts fails it once under way', () async {
      final d = device();
      final wizard = _wizard(d);
      await wizard.startCapture();
      await wizard.finishCapture();
      d.holdLog = Completer();
      final starting = wizard.startTesting();
      await pumpEventQueue();

      d.endOnFlipper(EmulationEnd.linkLost);
      d.holdLog!.complete();
      await starting;
      await pumpEventQueue();

      expect(_error(wizard), ReaderKeyWizardError.linkLost);
      expect(d.stops, 2, reason: "the capture's, and the test let go");
    });
  });

  group('stopping the tests', () {
    Future<(FakeDevice, ReaderKeyWizard)> testing() async {
      final device = FakeDevice()
        ..onStop = _reader(threeKeys(), [_auth(0, 'A', failed: 6)]);
      final wizard = _wizard(device);
      await _capture(wizard);
      return (device, wizard);
    }

    test('ends the emulation, and going on tests the same keys again, '
        'under its number', () async {
      final (device, wizard) = await testing();
      await wizard.answer(opened: false);
      expect(_testing(wizard).keys, {(0, MfcKeyType.a): keyHex(2)});
      // The reader refused 0A: a test it counted would rule out every other
      // with that key.
      device.onStop = _reader([], [_auth(0, 'A', failed: 1)]);
      final stops = device.stops;

      await wizard.stopTesting();

      expect(device.stops, stops + 1);
      expect((wizard.state as WizardStopped).test.number, 2);
      expect(wizard.testsRun, 1, reason: 'unanswered, it did not count');
      expect(wizard.history, hasLength(1));
      final starts = device.starts;

      await wizard.keepTesting();

      expect(device.starts, starts + 1);
      final test = _testing(wizard);
      expect(test.number, 2);
      expect(test.keys, {(0, MfcKeyType.a): keyHex(2)});
    });

    test('after a repeat goes on with the keys repeated', () async {
      final (device, wizard) = await testing();
      // The reader takes key 3, but the user saw nothing open.
      device.onStop = _reader([], [_auth(0, 'A', ok: 1)]);
      await wizard.repeatTest();
      expect(_testing(wizard).number, 1);

      await wizard.stopTesting();
      expect((wizard.state as WizardStopped).test.number, 1);
      await wizard.keepTesting();

      expect(_testing(wizard).keys, {(0, MfcKeyType.a): keyHex(3)});
    });

    test('stays stopped when the stop or its log fails', () async {
      final (device, wizard) = await testing();
      device
        ..stopUnanswered = true
        ..onStop = null;

      await wizard.stopTesting();
      expect((wizard.state as WizardStopped).test.number, 1);

      device.stopUnanswered = false;
      await wizard.keepTesting();
      expect(_testing(wizard).number, 1);
      // No log is written for this one.
      await wizard.stopTesting();

      expect((wizard.state as WizardStopped).test.number, 1);
      expect(wizard.history, isEmpty);
    });

    test('read again on retry is still stopped, its keys untested', () async {
      final (device, wizard) = await testing();
      device
        ..onStop = _reader([], [_auth(0, 'A', failed: 1)])
        ..failReadOnce.add(pathEmulationLog);
      await wizard.stopTesting();
      expect(_error(wizard), ReaderKeyWizardError.storage);

      await wizard.retry();

      expect((wizard.state as WizardStopped).test.number, 1);
      expect(wizard.testsRun, 0);
      expect(wizard.history, isEmpty);
      await wizard.keepTesting();
      expect(_testing(wizard).keys, {(0, MfcKeyType.a): keyHex(3)});
    });

    test('keeps what the stopped round found', () async {
      final (device, wizard) = await testing();
      wizard.deeper = true;
      device.onStop = _reader(_oneKey(5, sector: 1), [
        _auth(0, 'A', ok: 1),
        _auth(1, 'A', failed: 2),
      ]);

      await wizard.stopTesting();

      expect(wizard.state, isA<WizardStopped>());
      expect({
        for (final slot in wizard.slots) slot.slot: slot.keys,
      }, containsPair((1, MfcKeyType.a), [keyHex(5)]));
    });

    test(
      'after one opened goes back to it, and on from where they stopped',
      () async {
        final (device, wizard) = await testing();
        device.onStop = _reader([], [_auth(0, 'A', ok: 1)]);
        await wizard.answer(opened: true);
        await wizard.keepTesting();
        expect(_testing(wizard).number, 2);

        await wizard.stopTesting();

        final opened = wizard.state as WizardOpened;
        expect(opened.test.number, 1);
        expect(opened.more, isTrue);
        expect(opened.dump.keyOf(0, MfcKeyType.a), keyHex(3));
        await wizard.keepTesting();
        expect(_testing(wizard).number, 2);
        expect(_testing(wizard).keys, {(0, MfcKeyType.a): keyHex(2)});
      },
    );

    test('is no answer outside a test', () async {
      final (device, wizard) = await testing();
      device.onStop = _reader([], [_auth(0, 'A', ok: 1)]);
      await wizard.answer(opened: true);
      final stops = device.stops;

      await wizard.stopTesting();

      expect(device.stops, stops);
      expect(wizard.state, isA<WizardOpened>());
    });
  });

  group('a round the Flipper vouched for', () {
    test('is read again on retry, not emulated again', () async {
      final device = FakeDevice()
        ..onStop = _reader(_oneKey(1), [_auth(0, 'A', failed: 2)])
        ..failReadOnce.add(pathEmulationLog);
      final wizard = _wizard(device);
      await _capture(wizard);
      expect(_error(wizard), ReaderKeyWizardError.storage);

      await wizard.retry();
      await wizard.startTesting();

      expect(wizard.slots.single.keys, [keyHex(1)]);
      expect((device.starts, device.stops), (2, 1));
      expect(_testing(wizard).number, 1);
    });

    test('"it opened" read again on retry is still opened', () async {
      final device = FakeDevice()
        ..onStop = _reader(threeKeys(), [_auth(0, 'A', failed: 6)]);
      final wizard = _wizard(device);
      await _capture(wizard);
      device
        ..onStop = _reader([], [_auth(0, 'A', ok: 1)])
        ..failReadOnce.add(pathEmulationLog);
      await wizard.answer(opened: true);
      expect(_error(wizard), ReaderKeyWizardError.storage);

      await wizard.retry();

      expect(wizard.state, isA<WizardOpened>());
      expect(device.starts, 2);
    });

    test('and read back short of whole keeps what the reader wrote', () async {
      final device = FakeDevice();
      final wizard = _wizard(device);
      device.onStop = (files) {
        _readerWriting(wizard, 1, keyHex(7), [], [])(files);
        files[pathEmulationLog] = '${_auth(1, 'A', ok: 1)}\n';
      };
      await _capture(wizard);
      expect(_error(wizard), ReaderKeyWizardError.emulationLogCutShort);

      device.onStop = null;
      await wizard.retry();

      expect(
        MfcDump.parse(device.files[wizard.dumpPath]!).keyOf(1, MfcKeyType.a),
        keyHex(7),
      );
    });
  });

  group('a round that did not finish', () {
    test('testing deeper, runs again on retry, keeping what the reader '
        'wrote under the keys under test', () async {
      final device = FakeDevice()
        ..onStop = _reader(threeKeys(), [_auth(0, 'A', failed: 6)]);
      final wizard = _wizard(device, deeper: true);
      await _capture(wizard);
      device
        ..stopUnanswered = true
        ..onStop = _readerWriting(wizard, 1, keyHex(7), [], []);
      await wizard.answer(opened: false);
      expect(_error(wizard), ReaderKeyWizardError.stopUnconfirmed);

      device
        ..stopUnanswered = false
        ..onStop = null;
      await wizard.retry();

      expect(_testing(wizard).number, 1);
      expect(device.emulated(1), keyHex(7));
      expect(device.emulated(0), keyHex(3));
      expect(device.files.containsKey(_shadowOf(wizard)), isFalse);

      device.onStop = _reader([], [_auth(0, 'A', ok: 1), _auth(1, 'A', ok: 1)]);
      await wizard.answer(opened: false);
      expect(wizard.slots.firstWhere((s) => s.sector == 1).keys, [
        keyHex(7),
      ], reason: 'what the reader wrote is a key to test');
    });

    test('a shadow that will not parse is kept and said', () async {
      final device = FakeDevice();
      final wizard = _wizard(device);
      device.onStop = (files) {
        files[_shadowOf(wizard)] = 'Filetype: Flipper NFC device\nVersion: 4';
        _reader([], [_auth(0, 'A', ok: 1)])(files);
      };

      await _capture(wizard);

      expect(_error(wizard), ReaderKeyWizardError.shadowUnreadable);
      expect(device.files.containsKey(_shadowOf(wizard)), isTrue);
    });
  });

  group('fails, and says why, when', () {
    test('the firmware wrote no emulation log', () async {
      final device = FakeDevice()
        ..files[pathEmulationLog] = '${_oneKey(1).single}\nEnd\n';
      final wizard = _wizard(device);

      await wizard.startCapture();
      expect(
        device.files.keys,
        isNot(contains(pathEmulationLog)),
        reason: 'an earlier emulation is not this round',
      );
      await wizard.finishCapture();

      expect(_error(wizard), ReaderKeyWizardError.noEmulationLog);
    });

    test('the emulation log was cut short', () async {
      final device = FakeDevice()
        ..onStop = (files) => files[pathEmulationLog] = '${_auth(0, 'A')}\n';
      final wizard = _wizard(device);

      await _capture(wizard);

      expect(_error(wizard), ReaderKeyWizardError.emulationLogCutShort);
    });

    test(
      'the firmware does not know the log, before the reader comes',
      () async {
        final device = FakeDevice()..refuseLog = true;
        final wizard = _wizard(device);

        await wizard.startCapture();

        expect(_error(wizard), ReaderKeyWizardError.firmware);
        expect(ReaderKeyWizardError.firmware.retryable, isFalse);
        expect((device.starts, device.stops), (1, 1));
        expect(device.emulating, isNull);

        await wizard.retry();
        expect(device.starts, 1, reason: 'no retry of what cannot pass');
      },
    );

    test('asking for the log throws', () async {
      final device = FakeDevice()..logThrows = StateError('link gone');
      final wizard = _wizard(device);

      await wizard.startCapture();

      expect(_error(wizard), ReaderKeyWizardError.emulate);
      expect(device.stops, 1);
    });

    test('the Flipper does not emulate', () async {
      final wizard = _wizard(
        FakeDevice()..refuse = EmulateError.appStartFailed,
      );

      await wizard.startCapture();

      expect(_error(wizard), ReaderKeyWizardError.emulate);
    });

    test('another app is open on the Flipper', () async {
      final wizard = _wizard(FakeDevice()..refuse = EmulateError.busy);

      await wizard.startCapture();

      expect(_error(wizard), ReaderKeyWizardError.busy);
    });

    test('the stop throws', () async {
      final wizard = _wizard(
        FakeDevice()..stopThrows = StateError('link gone'),
      );

      await _capture(wizard);

      expect(_error(wizard), ReaderKeyWizardError.stopUnconfirmed);
    });

    test('there is no engine to crack with', () async {
      final device = FakeDevice()
        ..onStop = _reader(_oneKey(1), [_auth(0, 'A', failed: 2)]);
      final crack = FakeReaderCrack(
        onAttack: (_) => throw const NativeEngineUnavailable('no library'),
      );
      final wizard = _wizard(device, recoverer: crack);

      await _capture(wizard);

      expect(_error(wizard), ReaderKeyWizardError.engineUnavailable);
      expect(ReaderKeyWizardError.engineUnavailable.retryable, isFalse);
    });

    test('the SD card cannot be written', () async {
      final wizard = _wizard(FakeDevice()..failWrites = true);

      await wizard.startCapture();

      expect(_error(wizard), ReaderKeyWizardError.storage);
    });
  });

  test('a test that opens with none left after it says so, and Keep testing '
      'does nothing', () async {
    final device = FakeDevice()
      ..onStop = _reader(_oneKey(1), [_auth(0, 'A', failed: 2)]);
    final wizard = _wizard(device);
    await _capture(wizard);
    device.onStop = _reader([], [_auth(0, 'A', ok: 1)]);

    await wizard.answer(opened: true);

    final state = wizard.state as WizardOpened;
    expect(state.test.keys, {(0, MfcKeyType.a): keyHex(1)});
    expect(state.more, isFalse, reason: 'the capture met the blank key');
    final starts = device.starts;
    await wizard.keepTesting();
    expect(wizard.state, same(state));
    expect(device.starts, starts);
  });

  test('a save cut short leaves no half card, and the name free', () async {
    final device = FakeDevice()..cutWrites = true;
    final wizard = _wizard(device);
    final dump = MfcDump.blank(uid: _uid).withKey(0, MfcKeyType.a, keyHex(3));
    final opened = WizardOpened(ReaderKeyTest(1, const {}), dump, more: false);

    expect(
      await wizard.save('/ext/nfc/door.nfc', opened),
      ReaderKeySave.failed,
    );
    expect(device.files.keys, isNot(contains('/ext/nfc/door.nfc')));

    device.cutWrites = false;
    expect(await wizard.save('/ext/nfc/door.nfc', opened), ReaderKeySave.saved);
  });

  test('a save that cannot look first deletes nothing', () async {
    final device = FakeDevice()
      ..failSizes = true
      ..files['/ext/nfc/door.nfc'] = 'mine';
    final wizard = _wizard(device);
    final dump = MfcDump.blank(uid: _uid);
    final opened = WizardOpened(ReaderKeyTest(1, const {}), dump, more: false);

    expect(
      await wizard.save('/ext/nfc/door.nfc', opened),
      ReaderKeySave.failed,
    );
    expect(device.files['/ext/nfc/door.nfc'], 'mine');
  });

  test('saving never overwrites a file, and says when it fails', () async {
    final device = FakeDevice()..files['/ext/nfc/door.nfc'] = 'mine';
    final wizard = _wizard(device);
    final dump = MfcDump.blank(uid: _uid).withKey(0, MfcKeyType.a, keyHex(3));
    // Each save a card of its own: none renames another.
    WizardOpened opened(int number) =>
        WizardOpened(ReaderKeyTest(number, const {}), dump, more: false);

    expect(
      await wizard.save('/ext/nfc/door.nfc', opened(1)),
      ReaderKeySave.exists,
    );
    expect(device.files['/ext/nfc/door.nfc'], 'mine');
    expect(wizard.savedTo(opened(1).test), isNull);
    expect(
      await wizard.save('/ext/nfc/door2.nfc', opened(2)),
      ReaderKeySave.saved,
    );
    expect(device.files['/ext/nfc/door2.nfc'], dump.render());

    device.files['/ext/nfc/gate.shd'] = 'a reader wrote to the old gate';
    expect(
      await wizard.save('/ext/nfc/gate.nfc', opened(3)),
      ReaderKeySave.exists,
      reason: 'the Flipper would load the shadow in its place',
    );

    device.failWrites = true;
    expect(
      await wizard.save('/ext/nfc/door3.nfc', opened(4)),
      ReaderKeySave.failed,
    );
    expect(wizard.savedTo(opened(4).test), isNull);
  });

  test('saving a saved card again renames it on the Flipper', () async {
    final device = FakeDevice();
    final wizard = _wizard(device);
    final dump = MfcDump.blank(uid: _uid).withKey(0, MfcKeyType.a, keyHex(3));
    final first = WizardOpened(ReaderKeyTest(1, const {}), dump, more: false);
    final second = WizardOpened(ReaderKeyTest(2, const {}), dump, more: false);
    await wizard.save('/ext/nfc/other.nfc', second);
    var told = 0;
    wizard.addListener(() => told++);

    await wizard.save('/ext/nfc/door.nfc', first);
    expect(told, 1);
    final writes = device.writes;
    expect(await wizard.save('/ext/nfc/gate.nfc', first), ReaderKeySave.saved);

    expect(device.writes, writes, reason: 'moved, not written again');
    expect(device.files.keys, isNot(contains('/ext/nfc/door.nfc')));
    expect(device.files['/ext/nfc/gate.nfc'], dump.render());
    expect(device.files.keys, contains('/ext/nfc/other.nfc'));
    expect(wizard.savedTo(first.test), '/ext/nfc/gate.nfc');
    expect(
      await wizard.save('/ext/nfc/gate.nfc', first),
      ReaderKeySave.saved,
      reason: 'its own name',
    );

    expect(
      await wizard.save('/ext/nfc/other.nfc', first),
      ReaderKeySave.exists,
    );
    expect(device.files['/ext/nfc/gate.nfc'], dump.render());

    device.files['/ext/nfc/GATE.nfc'] = 'the volume finds the card itself';
    expect(
      await wizard.save('/ext/nfc/GATE.nfc', first),
      ReaderKeySave.saved,
      reason: 'a name recased is the same file, to a volume blind to case',
    );
    expect(wizard.savedTo(first.test), '/ext/nfc/GATE.nfc');

    device.failRenames = true;
    expect(
      await wizard.save('/ext/nfc/porch.nfc', first),
      ReaderKeySave.failed,
    );
    expect(wizard.savedTo(first.test), '/ext/nfc/GATE.nfc');
  });

  test(
    'left as a round is read back, nothing more is written or started',
    () async {
      final device = FakeDevice()
        ..onStop = _reader(threeKeys(), [_auth(0, 'A', failed: 6)]);
      final wizard = ReaderKeyWizard(
        device: device,
        identity: MfcIdentity.generated(uid: _uid),
        recoverer: FakeReaderCrack(),
        filterOver: FakeReaderKeys.new,
      );
      await wizard.startCapture();
      device.holdRead = Completer();
      final finishing = wizard.finishCapture();
      await pumpEventQueue();
      final (writes, starts) = (device.writes, device.starts);

      wizard.dispose();
      device.holdRead!.complete();
      await finishing;

      expect((device.writes, device.starts), (writes, starts));
    },
  );

  group('leaving the page', () {
    ReaderKeyWizard undisposed(FakeDevice device) => ReaderKeyWizard(
      device: device,
      identity: MfcIdentity.generated(uid: _uid),
      recoverer: FakeReaderCrack(),
      filterOver: FakeReaderKeys.new,
    );

    test('mid-capture stops the emulation', () async {
      final device = FakeDevice();
      final wizard = undisposed(device);
      await wizard.startCapture();

      wizard.dispose();
      await Future<void>.delayed(Duration.zero);

      expect(device.stops, 1);
    });

    test('mid-test stops the emulation', () async {
      final device = FakeDevice()
        ..onStop = _reader(_oneKey(1), [_auth(0, 'A', failed: 2)]);
      final wizard = undisposed(device);
      await _capture(wizard);
      expect(wizard.state, isA<WizardTesting>());

      wizard.dispose();
      await Future<void>.delayed(Duration.zero);

      expect(device.stops, 2);
    });

    test('while the Flipper starts stops it once started', () async {
      final device = FakeDevice()..holdStart = Completer();
      final wizard = undisposed(device);
      final starting = wizard.startCapture();
      await Future<void>.delayed(Duration.zero);
      expect(device.starts, 1);

      wizard.dispose();
      device.holdStart!.complete();
      await starting;

      expect(device.stops, 1);
    });

    test('while the log is asked for stops it once answered', () async {
      final device = FakeDevice()..holdLog = Completer();
      final wizard = undisposed(device);
      final starting = wizard.startCapture();
      await Future<void>.delayed(Duration.zero);
      expect(device.logRequests, 1);

      wizard.dispose();
      device.holdLog!.complete();
      await starting;

      expect(device.stops, 1);
    });

    test('during the upload never starts it', () async {
      final device = FakeDevice()..holdWrite = Completer();
      final wizard = undisposed(device);
      final starting = wizard.startCapture();
      await Future<void>.delayed(Duration.zero);

      wizard.dispose();
      device.holdWrite!.complete();
      await starting;

      expect(device.starts, 0);
    });
  });

  test('a second tap while a round runs does nothing', () async {
    final device = FakeDevice()
      ..onStop = _reader(threeKeys(), [_auth(0, 'A', failed: 6)]);
    final wizard = _wizard(device);

    await Future.wait([wizard.startCapture(), wizard.startCapture()]);
    expect((device.writes, device.starts, device.logRequests), (1, 1, 1));

    await Future.wait([wizard.finishCapture(), wizard.finishCapture()]);
    expect(device.stops, 1);
    await Future.wait([wizard.startTesting(), wizard.startTesting()]);
    expect(device.starts, 2);

    device.onStop = _reader([], [_auth(0, 'A', ok: 1)]);
    await Future.wait([
      wizard.answer(opened: false),
      wizard.answer(opened: true),
    ]);
    expect(device.stops, 2);
    expect(_testing(wizard).number, 2);
  });

  test('answers and keep-testing count only where they belong', () async {
    final device = FakeDevice()..onStop = _reader([], []);
    final wizard = _wizard(device);

    await wizard.answer(opened: true);
    await wizard.keepTesting();
    await wizard.finishCapture();
    await wizard.startTesting();
    await wizard.retry();

    expect(wizard.state, isA<WizardIdle>());
    expect(device.starts, 0);
  });

  test("the card's cuid is the firmware's", () {
    expect(MfcDump.blank(uid: const [1, 2, 3, 4]).cuid, 0x01020304);
    expect(MfcDump.blank(uid: const [0x91, 2, 3, 4]).cuid, 0x91020304);
    expect(
      MfcDump.blank(uid: const [0x04, 0xA1, 0xB2, 0xF3, 0xC4, 0xD5, 0xE6]).cuid,
      0xF3C4D5E6,
    );
  });
}
