// What a kept line turns into in Sentry Logs - ADR 0013 §2 and §5.
//
// Through a real hub with the production sinks over it, for the reason
// `sentry_capture.dart` gives: `kept_sink_test.dart` stops at a fake sink, and
// the lifecycle tests run on a fake SDK whose logger does nothing, so neither
// sees the level a line is sent at or the scrub `_reportKept` does on the way.
import 'dart:collection';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/logging.dart';
import 'package:qunleashed/services/telemetry/scrub.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'diagnostics_prefs.dart';
import 'quiet_log.dart';
import 'sentry_capture.dart';

void main() {
  // `wireSinks` wires nothing without a yes on record.
  setUp(() => SharedPreferences.setMockInitialValues(answeredYes));

  test('kept lines reach Sentry Logs at their level, scrubbed', () async {
    Scrub.debugUseHomes([r'C:\Users\Myte']);
    addTearDown(() => Scrub.debugUseHomes(null));
    final seen = await wiredHub();

    // Three bodies, so the console's fold of a repeated line cannot merge
    // them, and found by marker: the hub's own start logs too.
    quietly(() {
      LogService.error(r'[T1] could not open C:\Users\Myte\badge.nfc');
      LogService.warn('[T2] the link is slow');
      LogService.caught('[T3] the read was refused');
    });
    bool arrived(String marker) =>
        seen.logs.any((log) => log.body.contains(marker));
    await settleAndClose(
      seen,
      until: () => ['[T1]', '[T2]', '[T3]'].every(arrived),
    );
    SentryLog sent(String marker) =>
        seen.logs.singleWhere((log) => log.body.contains(marker));

    expect(sent('[T1]').level, SentryLogLevel.error);
    expect(sent('[T2]').level, SentryLogLevel.warn);
    // §5: `caught` is kept and not alerted on, so it must not go as a warning.
    expect(sent('[T3]').level, SentryLogLevel.info);
    // The test's own hook stands in for `scrubLog`, so this is `_reportKept`'s
    // own scrub and nothing else.
    expect(sent('[T1]').body, endsWith(r'[T1] could not open ~\<name>.nfc'));
  });

  test(
    'a scrub that throws is counted, and what it held is not sent',
    () async {
      final seen = await captureSignals();
      // Data that throws when read stands in for a bug in the scrubber: no
      // real input makes it throw since #848. Through the app's own hook, so
      // one left calling the scrubber bare fails here.
      final event = SentryEvent(breadcrumbs: [Breadcrumb(data: _Unreadable())]);

      final out = await appOptions().beforeSend!(event, Hint());
      await settleAndClose(seen, until: () => seen.metrics.isNotEmpty);

      expect(out, isNull);
      expect(seen.metric.name, 'telemetry.scrub_failed');
      expect(seen.attributes, containsPair('kind', 'event'));
      expect(seen.attributes, containsPair('error', 'StateError'));
    },
  );
}

/// Breadcrumb data that throws as soon as it is read.
class _Unreadable extends MapBase<String, dynamic> {
  @override
  Object? operator [](Object? key) => throw StateError('unreadable');

  @override
  void operator []=(String key, Object? value) {}

  @override
  void clear() {}

  @override
  Iterable<String> get keys => throw StateError('unreadable');

  @override
  Object? remove(Object? key) => null;
}
