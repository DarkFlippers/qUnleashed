// The two things every test that waits on real I/O has to know.
//
// Both lived somewhere narrower first. `runUntil` was in `archive_fakes.dart`,
// whose own doc said it was there rather than in the one file that needed it
// "because every archive test that waits on real I/O has to know it" - and
// then #514 wanted it from a storage test, where importing `archive_fakes`
// drags flipperlib and the archive controllers in for one loop. `onPlatform`
// is the same story with three copies.
import 'dart:async' show FutureOr;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

/// Interleaves real-clock slices with pumps until [done], or fails saying
/// [reason].
///
/// **The `pump` inside the loop is load-bearing and not a tidy-up.** A test
/// that waits on real file I/O needs [WidgetTester.runAsync], because
/// `testWidgets`' fake clock does not run that to completion - while the code
/// under test needs the fake clock advanced between those slices, so a single
/// `runAsync` with a poll inside it never completes. Two further rules fall
/// out of the same fact, and both of them hung a test in this repository past
/// its own per-test timeout before they were understood:
///
///  * **no `WidgetTester` call inside `runAsync`.** A `tap` in there does not
///    come back.
///  * **never await a fake-zone future inside `runAsync`.** It suspends the
///    clock whose queue that future is waiting on, and the per-test timeout is
///    itself a fake timer, so neither breaks the deadlock.
///
/// Bounded rather than a bare `while`: a condition that never comes true
/// should fail in seconds rather than hang until the ten-minute timeout.
/// [frame] moves the fake clock on each time, for code that waits on a timer.
///
/// [steps] is not a measured margin - the live-page case in
/// `archive_bulk_outlives_page_test.dart` is what certifies it, because that
/// one fails if the budget is too short for the continuation to run.
///
/// [done] is asserted at the end rather than assumed, so a loop that merely
/// ran out fails here instead of letting the assertions after it hold
/// vacuously against work that had not happened yet.
Future<void> runUntil(
  WidgetTester tester,
  FutureOr<bool> Function() done, {
  required String reason,
  int steps = 200,
  Duration frame = Duration.zero,
}) async {
  for (var i = 0; i < steps && !await done(); i++) {
    await _turn(tester, frame);
  }
  expect(await done(), isTrue, reason: reason);
}

/// The same slices for what must *not* come, which has no sign to wait for.
/// Give it the time a wrong answer would take, and an animation its [frame]s.
Future<void> runTurns(
  WidgetTester tester, {
  int turns = 15,
  Duration frame = const Duration(milliseconds: 20),
}) async {
  for (var i = 0; i < turns; i++) {
    await _turn(tester, frame);
  }
}

/// Waits until [what] is on screen, which can take real file reads and writes,
/// and then until a page has slid in: a tap before that misses its buttons.
Future<void> shows(WidgetTester tester, Finder what) async {
  await runUntil(
    tester,
    () => what.evaluate().isNotEmpty,
    reason: '${what.describeMatch(Plurality.one)} should come up',
    steps: 400,
    frame: const Duration(milliseconds: 20),
  );
  await tester.pump(const Duration(seconds: 1));
  expect(what, findsOneWidget);
}

Future<void> _turn(WidgetTester tester, Duration frame) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 5)),
  );
  await tester.pump(frame);
}

/// Runs [body] as if on [platform].
///
/// Applied around the body and cleared in a `finally` rather than in a `setUp`
/// and a teardown: `flutter_test` asserts every foundation debug variable is
/// unset when the *body* ends, and a teardown registered with `addTearDown`
/// runs after that check. The `finally` is also what stops a failing case
/// leaking its platform into the next one and turning one red case into a
/// cascade that reads as a platform bug.
///
/// `folder_pick_test.dart` and `picker_memory_test.dart` keep their own: the
/// first closes over a group variable rather than taking the platform as an
/// argument, and rewriting either buys nothing but a smaller diff elsewhere.
Future<T> onPlatform<T>(
  TargetPlatform platform,
  Future<T> Function() body,
) async {
  debugDefaultTargetPlatformOverride = platform;
  try {
    return await body();
  } finally {
    debugDefaultTargetPlatformOverride = null;
  }
}
