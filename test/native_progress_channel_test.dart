// The loop a native engine that reports progress is watched and stopped through.
//
// It was written out by hand in each recoverer, where nothing could reach it:
// this suite has no engine, so a recoverer fails in its isolate before the
// first look at the channel. A Stop that was never written would have passed
// every test there was. Here the test stands in for the engine - it writes the
// words the C side writes, at the address the C side is given.
//
// `testWidgets` for its fake clock and nothing else. It also fails a test that
// leaves a timer running, so each of these disposes its channel itself.
import 'dart:async';
import 'dart:ffi';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/mifare/hardnested_recoverer.dart';
import 'package:qunleashed/pages/tools/subghz/seed/faaccrack_recoverer.dart';
import 'package:qunleashed/pages/tools/subghz/seed/seed_models.dart';
import 'package:qunleashed/services/native.dart';

const _interval = Duration(milliseconds: 250);

/// The engine's end of [channel]: the struct it was handed the address of.
NativeProgress _engine(NativeProgressChannel channel) =>
    Pointer<NativeProgress>.fromAddress(channel.address).ref;

void main() {
  testWidgets('says nothing until the engine has begun', (tester) async {
    final seen = <double>[];
    final channel = NativeProgressChannel(
      interval: _interval,
      onProgress: seen.add,
    );
    final engine = _engine(channel);

    engine.permille = 470;
    await tester.pump(_interval);
    expect(seen, isEmpty, reason: 'nothing has started, so there is no figure');

    engine.started = 1;
    await tester.pump(_interval);
    expect(seen, [0.47]);

    channel.dispose();
  });

  testWidgets('the first figure is reported, zero included', (tester) async {
    final seen = <double>[];
    final channel = NativeProgressChannel(
      interval: _interval,
      onProgress: seen.add,
    );
    _engine(channel).started = 1;

    await tester.pump(_interval);
    expect(seen, [
      0.0,
    ], reason: 'zero percent of a search that runs is not "nothing has begun"');

    channel.dispose();
  });

  // Every call becomes a rebuild, and an attack can stay on one thousandth for
  // hundreds of looks.
  testWidgets('a figure is reported once, however often it is read', (
    tester,
  ) async {
    final seen = <double>[];
    final channel = NativeProgressChannel(
      interval: _interval,
      onProgress: seen.add,
    );
    final engine = _engine(channel)
      ..started = 1
      ..permille = 470;

    await tester.pump(_interval);
    await tester.pump(_interval);
    await tester.pump(_interval);
    expect(seen, [0.47]);

    engine.permille = 471;
    await tester.pump(_interval);
    expect(seen, [0.47, 0.471], reason: 'a thousandth is enough of a move');

    channel.dispose();
  });

  // What a run of several searches rests on. The page clears the figure between
  // two of them, so the next one has to say it again even when it is the same -
  // and a Stop left over from the one before would end it at once.
  testWidgets('a new channel starts from nothing', (tester) async {
    final seen = <double>[];
    for (var run = 0; run < 2; run++) {
      final channel = NativeProgressChannel(
        interval: _interval,
        onProgress: seen.add,
      );
      final engine = _engine(channel);
      expect(
        (engine.permille, engine.abort, engine.started, engine.threadsStarted),
        (0, 0, 0, 0),
      );
      engine
        ..permille = 470
        ..abort = 1
        ..started = 1
        ..threadsStarted = 8;
      await tester.pump(_interval);
      channel.dispose();
    }
    expect(seen, [0.47, 0.47]);
  });

  testWidgets('a Stop reaches the engine at the next look', (tester) async {
    var stopping = false;
    final channel = NativeProgressChannel(
      interval: _interval,
      isCancelled: () => stopping,
    );
    final engine = _engine(channel);

    await tester.pump(_interval);
    expect(engine.abort, 0, reason: 'nobody has asked for anything');

    // Neither begun nor reporting to anyone, on purpose: a hardnested attack
    // unpacks its tables and builds its candidates before `started` is set, and
    // Stop is on offer the whole time.
    stopping = true;
    await tester.pump(_interval);
    expect(engine.abort, isNot(0));

    channel.dispose();
  });

  testWidgets('the workers are counted once the engine has said', (
    tester,
  ) async {
    final channel = NativeProgressChannel(interval: _interval);
    expect(channel.threadsStarted, 0);

    _engine(channel).threadsStarted = 8;
    expect(channel.threadsStarted, 8);

    channel.dispose();
  });

  testWidgets('nothing is asked or reported after dispose', (tester) async {
    var asked = 0;
    final seen = <double>[];
    final channel = NativeProgressChannel(
      interval: _interval,
      onProgress: seen.add,
      isCancelled: () {
        asked++;
        return false;
      },
    );
    _engine(channel).started = 1;
    await tester.pump(_interval);
    expect((asked, seen.length), (1, 1));

    channel.dispose();
    await tester.pump(_interval * 4);
    expect((asked, seen.length), (1, 1), reason: 'the memory is gone by now');
  });

  // The class can be right and a Stop still go nowhere, if a recoverer does not
  // hand its own over. The search cannot run here, but both of these make their
  // channel before they first wait, so the look can be made by hand.
  //
  // Not Ultralight-C: it asks its engine to test itself first, and without one
  // gives up before there is a channel.
  group('a recoverer hands its Stop to the channel, and ends it', () {
    final recoverers = <String, Future<void> Function(bool Function())>{
      'hardnested': (isCancelled) => NativeHardnestedRecoverer().recoverKey(
        cuid: 0x11223344,
        ntEnc: const [1, 2],
        parEnc: const [0, 0],
        isCancelled: isCancelled,
      ),
      'seed': (isCancelled) => NativeFaaccrackRecoverer().recover(
        manufacturer: SeedManufacturer.bft,
        fix: 1,
        hops: const [1, 2, 3],
        isCancelled: isCancelled,
      ),
    };
    recoverers.forEach((name, recover) {
      test(name, () async {
        late Timer poll;
        late void Function(Timer) look;
        var asked = 0;
        final search = runZoned(
          () => recover(() {
            asked++;
            return true;
          }),
          zoneSpecification: ZoneSpecification(
            createPeriodicTimer: (self, parent, zone, period, onTick) {
              look = onTick;
              return poll = parent.createPeriodicTimer(zone, period, onTick);
            },
          ),
        );

        look(poll);
        expect(asked, 1);

        await expectLater(search, throwsA(isA<NativeEngineUnavailable>()));
        expect(poll.isActive, isFalse);
      });
    });
  });
}
