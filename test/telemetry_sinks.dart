// The process-wide hooks `Telemetry` installs, put back.
//
// `Telemetry.start()` wires six sinks and raises flipperlib's level, and
// `_wireSinks` is deliberately one list in production so that adding one means
// editing one place. A test that resets them by hand is the other half of that
// list, so there is one copy of it here rather than one per file: two files
// already needed it, and the second was written by copying the first.
//
// Call it from a `tearDown` or an `addTearDown`. It is unconditional on
// purpose - a case whose `Telemetry` never came up has nothing installed, and
// nulling a null costs nothing.
import 'package:flipperlib/flipperlib.dart'
    show FlipperLogLevel, Log, flipperUsbFaultSink;
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/connection/connect_report.dart';
import 'package:qunleashed/services/guarded.dart';
import 'package:qunleashed/services/http/app_http.dart';
import 'package:qunleashed/services/logging.dart';

void resetTelemetrySinks() {
  guardedFailureSink = null;
  LogService.keptSink = null;
  LogService.breadcrumbSink = null;
  AppHttp.exchangeSink = null;
  connectFailureSink = null;
  flipperUsbFaultSink = null;
  Log.sink = null;
  Log.level = FlipperLogLevel.info;
}

/// One line per call the production hook made from here to the end of the case,
/// as `attempt/transport/kind`.
List<String> recordConnectFailures() {
  final counted = <String>[];
  connectFailureSink = (
    kind,
    error,
    stack, {
    required attempt,
    required isBle,
  }) => counted.add('${attempt.name}/${transportLabel(isBle)}/${kind.name}');
  addTearDown(resetTelemetrySinks);
  return counted;
}
