// What a USB failure on Android turns into - ADR 0013 §2's `flipperUsbFaultSink`
// row. Through a real hub with its transport replaced, like
// `connect_failure_report_test.dart` and for its reason.
//
// Which failures reach the hook at all, and that a cable pulled out is none of
// them, is flipperlib's half: `usb_android_port_test.dart` there.
import 'package:flipperlib/flipperlib.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/telemetry/scrub.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'diagnostics_prefs.dart';
import 'sentry_capture.dart';
import 'telemetry_sinks.dart';

/// A write the Flipper stopped taking, in the driver's own words.
const _sentence =
    'write failed: Error writing 64 bytes at offset 512 of total 1052 '
    'after 2093msec, rc=-1';

FlipperUsbFault _fault({
  FlipperUsbOperation operation = FlipperUsbOperation.write,
  FlipperUsbFaultKind kind = FlipperUsbFaultKind.timeout,
  String? detail = _sentence,
}) => FlipperUsbFault(
  operation: operation,
  kind: kind,
  driver: 'usb_serial CdcAcm',
  elapsed: const Duration(milliseconds: 2095),
  detail: detail,
  writeBytes: 1052,
  linkAge: const Duration(seconds: 84),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues(answeredYes));
  tearDown(resetTelemetrySinks);

  test('a USB failure is counted, with what failed and how', () async {
    final seen = await wiredHub();

    flipperUsbFaultSink!(_fault());
    await settleAndClose(seen, until: () => seen.metrics.isNotEmpty);

    expect(seen.metric.name, 'device.usb.failed');
    expect(
      seen.attributes,
      allOf(
        containsPair('operation', 'write'),
        containsPair('kind', 'timeout'),
        containsPair('driver', 'usb_serial CdcAcm'),
      ),
    );
  });

  test('and is an issue that says enough to look into it', () async {
    final seen = await wiredHub();

    flipperUsbFaultSink!(_fault());
    await settleAndClose(seen, until: () => seen.events.isNotEmpty);

    final event = seen.events.single;
    expect(event.message?.formatted, 'Android USB write failed: timeout');
    expect(event.level, SentryLevel.error);
    expect(event.fingerprint, ['device.usb', 'write', 'timeout']);
    expect(event.contexts['usb'], {
      'operation': 'write',
      'kind': 'timeout',
      'driver': 'usb_serial CdcAcm',
      'detail': _sentence,
      'bytes': 1052,
      'elapsed_ms': 2095,
      'link_ms': 84000,
      'stack': 'reporter',
    });
    // With an exception the SDK would upload a replay for it.
    expect(event.exceptions ?? const [], isEmpty);
  });

  test('an issue is raised once per operation and kind, and every failure is '
      'counted', () async {
    final seen = await wiredHub();

    for (var i = 0; i < 3; i++) {
      flipperUsbFaultSink!(_fault());
    }
    flipperUsbFaultSink!(_fault(kind: FlipperUsbFaultKind.error));
    flipperUsbFaultSink!(_fault(operation: FlipperUsbOperation.dtr));
    await settleAndClose(
      seen,
      until: () => seen.metrics.length >= 5 && seen.events.length >= 3,
    );

    expect(seen.metrics, hasLength(5));
    expect([
      for (final event in seen.events) event.fingerprint!.skip(1).join(' '),
    ], unorderedEquals(['write timeout', 'write error', 'dtr timeout']));
  });

  test('a failure the driver says nothing about is still an issue', () async {
    final seen = await wiredHub();

    flipperUsbFaultSink!(
      const FlipperUsbFault(
        operation: FlipperUsbOperation.open,
        kind: FlipperUsbFaultKind.refused,
        driver: 'usb_serial CdcAcm',
        elapsed: Duration(milliseconds: 40),
      ),
    );
    await settleAndClose(seen, until: () => seen.events.isNotEmpty);

    expect(
      (seen.events.single.contexts['usb'] as Map).keys,
      unorderedEquals(['operation', 'kind', 'driver', 'elapsed_ms', 'stack']),
    );
  });

  test('a file name in what the driver said does not leave', () async {
    final seen = await wiredHub();

    flipperUsbFaultSink!(_fault(detail: 'no /ext/nfc/Office badge.nfc'));
    await settleAndClose(
      seen,
      until: () => seen.metrics.isNotEmpty && seen.events.isNotEmpty,
    );

    expect(
      (seen.events.single.contexts['usb'] as Map)['detail'],
      'no /ext/nfc/<name>.nfc',
    );
    expect('${seen.attributes}', isNot(contains('Office badge')));
  });

  test('the log line keeps its numbers through the scrubber', () {
    final line = '[USB] ${_fault()}';

    expect(Scrub.outbound(line), line);
    expect(
      line,
      '[USB] write failed (timeout, usb_serial CdcAcm, 1052 bytes, '
      'after 2095 ms, link up 84 s): $_sentence',
    );
  });
}
