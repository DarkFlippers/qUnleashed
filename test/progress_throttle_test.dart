// The gate between a native engine's progress reports and a page rebuild.
//
// It had no test file at all, which is how a mutation that made
// `shouldEmit` return false survived the whole suite: every caller records the
// figure before asking, so a throttle that never says yes leaves the fields
// correct and the screen frozen. Two callers now depend on it - MIFARE Classic
// recovery and Ultralight-C - and in the Ultralight-C case the thing it is
// gating can sit at one percentage for a minute per segment, which is the
// longest a user is ever asked to look at an unchanging bar.
//
// Timing: everything about the delta rule is tested with the interval floor set
// to zero, so it is deterministic. The interval rule itself is the one thing
// that needs the wall clock, and it is tested in the direction that cannot
// flake - that a report arriving too soon is refused. A clock only moves
// forwards, so "not yet 50 ms" is not a race; "definitely 50 ms later" would
// be.
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/progress_throttle.dart';

void main() {
  group('the delta rule', () {
    test('the first report is emitted', () {
      final throttle = ProgressThrottle(minInterval: Duration.zero);

      expect(
        throttle.shouldEmit(0),
        isTrue,
        reason:
            'the engine publishes its first tick at zero, and a bar that '
            'has never been told anything is the one most in need of telling',
      );
    });

    test('a move smaller than the floor is refused', () {
      final throttle = ProgressThrottle(minInterval: Duration.zero);
      throttle.shouldEmit(0.5);

      expect(throttle.shouldEmit(0.5 + 0.001), isFalse);
      expect(
        throttle.shouldEmit(0.5 + 0.002),
        isTrue,
        reason:
            'the floor is inclusive, and the Ultralight-C engine publishes '
            'in whole permille - 0.001 at a time - so an exclusive one would '
            'drop every report it makes',
      );
    });

    test(
      'the floor is measured against the last report, not the last call',
      () {
        final throttle = ProgressThrottle(minInterval: Duration.zero);
        throttle.shouldEmit(0);

        // Three refusals that each move less than the floor, then one that is
        // past it in total. Measuring against the last *call* would refuse this
        // forever and the bar would never move on a slow sweep.
        expect(throttle.shouldEmit(0.0005), isFalse);
        expect(throttle.shouldEmit(0.001), isFalse);
        expect(throttle.shouldEmit(0.0015), isFalse);
        expect(throttle.shouldEmit(0.002), isTrue);
      },
    );

    test('a report that goes backwards is still a change', () {
      // A step boundary: the Ultralight-C recoverer publishes 1.0 for the step
      // that finished and then 0 for the one that started. An absolute
      // comparison is what lets the bar reset.
      final throttle = ProgressThrottle(minInterval: Duration.zero);
      throttle.shouldEmit(1.0);

      expect(throttle.shouldEmit(0), isTrue);
    });

    test('completion is always emitted, whatever the floor says', () {
      // The one report that must never be dropped: a bar left at 0.999 under a
      // finished job is the state every progress display is judged on.
      final throttle = ProgressThrottle(
        minDelta: 0.5,
        minInterval: const Duration(hours: 1),
      );
      throttle.shouldEmit(0.999);

      expect(throttle.shouldEmit(1.0), isTrue);
      expect(
        throttle.shouldEmit(1.0),
        isFalse,
        reason: 'but only the first time, or a finished job reports forever',
      );
    });
  });

  group('the interval rule', () {
    test('a second report in the same instant is refused', () {
      final throttle = ProgressThrottle(
        minInterval: const Duration(seconds: 30),
      );

      expect(
        throttle.shouldEmit(0),
        isFalse,
        reason:
            'the stopwatch starts with the throttle, so the first report '
            'waits out the floor too',
      );
      expect(throttle.shouldEmit(1.0 - 0.001), isFalse);
    });

    test('reset puts the floor back in front of the next report', () {
      // Called per step by the Ultralight-C controller, and on every new
      // segment: each step is its own 0..1, so a step starting must not be
      // compared with where the last one ended.
      final throttle = ProgressThrottle(minInterval: Duration.zero);
      expect(throttle.shouldEmit(0.4), isTrue);
      expect(throttle.shouldEmit(0.4), isFalse);

      throttle.reset();

      expect(
        throttle.shouldEmit(0.4),
        isTrue,
        reason: 'the same figure is news again after a reset',
      );
    });

    test('tick answers the interval alone', () {
      final throttle = ProgressThrottle(minInterval: Duration.zero);

      expect(throttle.tick(), isTrue);
      expect(
        ProgressThrottle(minInterval: const Duration(hours: 1)).tick(),
        isFalse,
      );
    });
  });
}
