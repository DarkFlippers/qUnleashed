// What `LogService` forwarded while a test ran.
//
// Replaces `LogService.history`, which is gone: ADR 0013 §1 makes Sentry the
// only channel, so the in-memory buffer that used to be the app's own record
// no longer exists. `keptSink` is the seam production uses, so a test that
// observes it is watching the thing that ships rather than a buffer kept alive
// for its benefit.
//
// What a line looks like here differs from the old history in two ways, and
// both are the point:
//
//  * **No timestamp.** The stamp was for a human reading a screen; Sentry
//    stamps its own. It is still applied to the console, which is where
//    `log_timestamp_test.dart` now looks for it.
//  * **No `(N×)` suffix.** The fold is still there — `LogService` forwards only
//    the first of a run, so the *number* of lines here matches what the old
//    history held — but the count was a display detail of the buffer.
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/logging.dart';

/// The bodies `LogService` forwarded, oldest first.
List<String> keptLines = <String>[];

/// The levels it forwarded them at, in step with [keptLines].
List<KeptLevel> keptLevels = <KeptLevel>[];

/// The function [recordKeptLines] installed, or null.
///
/// Exposed for the one test file that asserts on *who* is wired rather than on
/// what arrived: `telemetry_lifecycle_test.dart` has to tell "nothing is
/// installed" from "the recorder is installed", and `keptSink != null` cannot.
KeptLogSink? keptRecorder;

/// Starts recording, and stops at the end of the test.
///
/// Call from `setUp`. Installs the sink and clears both lists, so a test never
/// inherits another's; the teardown takes the sink off, because it is a static
/// and would otherwise outlive the list it appends to.
void recordKeptLines() {
  keptLines = <String>[];
  keptLevels = <KeptLevel>[];
  keptRecorder = (level, body) {
    keptLevels.add(level);
    keptLines.add(body);
  };
  LogService.keptSink = keptRecorder;
  addTearDown(() {
    LogService.keptSink = null;
    keptRecorder = null;
    keptLines = <String>[];
    keptLevels = <KeptLevel>[];
  });
}

/// The kept bodies containing [fragment], oldest first.
///
/// Moved here from `firmware_fixture.dart`, where it was unusable for anything
/// outside the firmware tests: reaching it dragged in the theme controller, the
/// push service and the feed fakes. It belongs next to the list it reads.
///
/// The bare `keptLines.where((l) => l.contains(...))` idiom is in about thirty
/// test files and four spell this exact `.toList()` form -
/// `archive_sort_settings_test.dart`, `assembler_failures_kept_test.dart`,
/// `settings_store_loads_test.dart`, `startup_prefs_test.dart`. None was
/// migrated: the move was to make the helper reachable, not a sweep, and a
/// sweep of thirty files is its own change.
List<String> keptAbout(String fragment) =>
    keptLines.where((line) => line.contains(fragment)).toList();

/// The level [line] was forwarded at.
///
/// The index hop `keptLevels[keptLines.indexOf(line)]`, which three other
/// files spell out - `archive_offline_actions_test.dart` has a local `levelOf`
/// that is this function character for character, `guarded_replay_test.dart`
/// and `icon_rasterize_failure_test.dart` inline it.
///
/// The `expect` buys a named failure, not a correct answer: `indexOf` returns
/// -1 for a line that was never kept and `keptLevels[-1]` is a bare
/// `RangeError` three frames from anything that mentions the fragment. It
/// cannot silently answer the wrong level, which an earlier version of this
/// comment claimed.
KeptLevel keptLevelOf(String line) {
  final at = keptLines.indexOf(line);
  expect(
    at,
    isNonNegative,
    reason: 'no kept line equal to:\n  $line\nkept: $keptLines',
  );
  return keptLevels[at];
}

/// Forgets what has been recorded so far, without taking the sink off.
///
/// For a test that logs during its own arrangement and wants to assert only on
/// what the act produced.
void clearKeptLines() {
  keptLines.clear();
  keptLevels.clear();
  // **And the fold.** `LogService.clearHistory`, which this replaced, reset
  // both; emptying only the lists leaves the trap open inside a single test:
  // arrange logs `[X] failed`, `clearKeptLines()`, act logs `[X] failed`
  // again - folded away, never forwarded, and the `hasLength(1)` that follows
  // fails as though the sink were never installed. `flutter_test_config.dart`
  // closes it between tests; this closes it within one.
  LogService.debugForgetLastKept();
}
