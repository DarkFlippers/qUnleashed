import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:sentry_flutter/sentry_flutter.dart';

import 'scrub.dart';

/// A handle on the operation being timed, for the few facts worth attaching.
///
/// Deliberately small and deliberately not an `ISentrySpan`. Feature code
/// calls [traced] the way it calls `guarded`, and what it can say about an
/// operation is "here is a fact" and "that happened again" — not the SDK's
/// whole span API. Narrow enough that a call site cannot accidentally report
/// something ADR 0013 §6 forbids.
abstract interface class TraceScope {
  /// Attaches one fact to the operation.
  ///
  /// String values are scrubbed on the way in, because this is sent. Numbers
  /// and bools go as they are — a count or a flag cannot carry a filename.
  ///
  /// §6 governs what belongs here more than the type does: MIFARE recovery
  /// reports its duration and the attack kind, never a key or a UID.
  void note(String key, Object? value);

  /// Counts an occurrence, reported as `<key>` with the total.
  ///
  /// §2 asks for this by name: a file upload restarts after auto-reconnect,
  /// so "how long did the transfer take" is meaningless without "and how many
  /// times did it start over".
  void count(String key);

  /// Says the operation did not do what was asked, though nothing threw.
  ///
  /// Several of the operations §2 names return a failure instead of raising
  /// one - `FirmwareInstaller.install` answers a failed install with the
  /// `UpdateState` it ended on. Without this, every failed install
  /// would be a successful transaction, which is worse than no transaction:
  /// the duration would be real and the verdict would be a lie.
  ///
  /// [why] is attached as `failure`, so the kinds can be told apart without
  /// opening each one. It is scrubbed, like any other string.
  void failed([String? why]);

  /// Says the user called the operation off.
  ///
  /// Separate from [failed] because the status is what a dashboard filters on,
  /// and `internal_error` is reserved for "some invariant was broken" - a
  /// Disconnect pressed mid-dial is not that. Sentry has `cancelled` (499) for
  /// exactly this, and without it an alert on a failed connect fires every
  /// time somebody changes their mind.
  ///
  /// Still not `ok`: the operation did not do what was asked, so its duration
  /// has to stay out of the success distribution.
  void cancelled();
}

/// The one implementation.
///
/// There is no second, no-op one, because there is nothing for it to do: an
/// unconfigured hub hands back a no-op span, so every `setData` below already
/// goes nowhere in a build with no DSN. A null scope would make every call
/// site ask a question whose answer never matters.
class _SpanScope implements TraceScope {
  _SpanScope(this._span);

  final ISentrySpan _span;
  final Map<String, int> _counts = {};

  @override
  void note(String key, Object? value) {
    // Numbers and bools go through untouched: neither can carry a filename,
    // and rewriting one into a string would change what the operation means.
    // **Everything else is stringified and scrubbed**, which the earlier
    // `value is String` test did not do - a list, a map or an exception object
    // went to `setData` whole, and `scrubTransaction` had not been written, so
    // there was no layer underneath.
    _span.setData(
      key,
      value is num || value is bool ? value : Scrub.outbound('$value'),
    );
  }

  @override
  void count(String key) {
    final total = (_counts[key] ?? 0) + 1;
    _counts[key] = total;
    _span.setData(key, total);
  }

  @override
  void failed([String? why]) {
    _verdict = const SpanStatus.internalError();
    if (why != null) note('failure', why);
  }

  @override
  void cancelled() {
    _verdict = const SpanStatus.cancelled();
    note('failure', 'cancelled');
  }

  /// What the body said about itself, read by [traced] whether the body
  /// returns or throws, so a verdict is not undone by the `ok` or the
  /// `internal_error` it would otherwise set.
  ///
  /// One field rather than a bool, because there are now two ways for a body
  /// to return normally and have failed, and they must not be reported with
  /// the same status: `internal_error` means an invariant broke, and an alert
  /// on it should not fire because somebody pressed Disconnect.
  SpanStatus? get verdict => _verdict;
  SpanStatus? _verdict;
}

/// The zone value [operationSpan] reads.
final Object _operation = Object();

/// The operation this call is made from, or null outside of one.
///
/// Null once it has finished, too: a timer or a listener made during an
/// operation keeps its zone for as long as it lives. The no-op span given past
/// `maxSpans` never counts as finished, so what it contains is dropped with it.
ISentrySpan? operationSpan() {
  final span = Zone.current[_operation] as ISentrySpan?;
  return span == null || span.finished ? null : span;
}

/// Times [body] as one operation a user waited on, and reports it.
///
/// [ADR 0013 §2](../../../docs/adr/0013-observability-with-sentry.md) names
/// what belongs here: connect, firmware install, file transfer, app install,
/// DFU and MIFARE recovery. Not every async call — these are the ones where
/// "it was slow" is a bug report somebody files.
///
/// ## Its own transaction, not a child span
///
/// `SentryNavigatorObserver` finishes a screen's transaction a few seconds
/// after the route settles. An operation started later would have no parent,
/// and one started sooner would make the screen last as long as it does. A
/// transaction of its own also matches what these are: a unit of work the user
/// started, not part of a screen load.
///
/// A child span *is* created when [body] of another operation makes the call,
/// which is how `file.batch` contains `file.transfer`. The zone says so, see
/// [operationSpan], and not the SDK's scope, which is one for the whole app: an
/// operation that only overlapped another became its child, and a child is not
/// counted. #771
///
/// ## It does not change what the caller sees
///
/// The result and any exception pass straight through, and the operation is
/// marked failed on the way - or cancelled, when the body said so before it
/// threw. Nothing here catches: a `traced` that swallowed would be a
/// reporting feature that broke the thing it reports on.
///
/// Cheap with no DSN rather than free: `startTransaction` on an unconfigured
/// hub returns a no-op span, so every `setData` goes nowhere, but the scope
/// object, its counter map and a zone are still made. These are operations
/// measured in seconds — one allocation each is not the thing to optimise, and
/// a second code path to avoid it would be one that nothing exercises.
Future<T> traced<T>(
  String operation,
  Future<T> Function(TraceScope trace) body, {
  String? description,
}) async {
  // Scrubbed once, before the branch. It used to be scrubbed only on the
  // parentless side, so whether a description was redacted depended on
  // whether something else happened to be tracing - a trap rather than a
  // rule. No call site passes one today, which is why it was not visible.
  final clean = description == null ? null : Scrub.outbound(description);
  final parent = operationSpan();
  final onScope = Sentry.getSpan();
  final span = parent == null
      ? Sentry.startTransaction(
          operation,
          operation,
          // The SDK links errors and logs to the span on the scope, also those
          // made inside [body]. What is there already stays, a screen included,
          // unless it is an operation that has ended. Its `finished` says so
          // too late for one that starts straight after it.
          bindToScope: onScope == null || onScope.endTimestamp != null,
        )
      : parent.startChild(operation, description: clean);
  if (clean != null && parent == null) {
    span.setData('description', clean);
  }

  final scope = _SpanScope(span);
  try {
    final value = await runZoned(
      () => body(scope),
      zoneValues: {_operation: span},
    );
    // The body's own verdict wins over "it returned normally", which is what
    // `failed()` exists for.
    span.status = scope.verdict ?? const SpanStatus.ok();
    return value;
  } catch (e) {
    // `internalError` and the throwable, so the transaction is searchable
    // alongside the issue `guarded` or the uncaught handler will have raised
    // for the same failure. The status yields to a verdict the body gave
    // first; the throwable is attached either way. A cancel that has to reach
    // the caller as a throw is still the user changing their mind, and
    // `cancelled` must not be overwritten with `internal_error` on the way
    // out. #636.
    span.status = scope.verdict ?? const SpanStatus.internalError();
    span.throwable = e;
    rethrow;
  } finally {
    // Awaited where the native SDK takes the report, which is quick, so
    // `await traced(...)` returning means it was handed over; a test that
    // closes the hub next would miss it otherwise. On Windows and Linux the
    // native SDK takes none from Dart, so there it is the request to Sentry. A
    // connection that failed must not wait for that before the user is told.
    // #771
    //
    // Only a transaction is sent. A child is awaited everywhere: one that is
    // still ending when its parent ends has the SDK send the parent twice.
    //
    // `catchError` and not `guarded`: this file is imported by feature code,
    // and `guarded` logs through `LogService`, which reports *through*
    // telemetry - a cycle. The guarantee is the same one, that this never
    // rejects, because it sits in a `finally` and a throw here would replace
    // the caller's own exception.
    final finished = span.finish().catchError((_) {});
    if (parent != null || !_finishIsARequest) await finished;
  }
}

bool get _finishIsARequest =>
    defaultTargetPlatform == TargetPlatform.windows ||
    defaultTargetPlatform == TargetPlatform.linux;
