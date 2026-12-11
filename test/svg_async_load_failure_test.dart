// An SVG that fails to load the way it does on a device - the asset channel
// answering later, not at once - is kept, retried, and never reaches the zone.
//
// The other SVG failure files cannot see this. The harness's asset mock
// answers a missing file synchronously, so `rootBundle.load` throws before
// `flutter_svg`'s cache stores the future and before `vector_graphics`
// attaches the `.ignore()` that keeps its rejection off the zone - the two
// places that leaked on a device (QUNLEASHED-2W, #513; QUNLEASHED-2X).
// `QSvg`'s doc in `lib/components/icon.dart` has that history. Here the
// channel answers null on a later microtask, as a platform channel does, and
// a rejection reaching the zone fails the case without any expectation.
//
// Its own file because the handler replaces the harness's asset mock for the
// rest of the isolate: the original is not exported, and clearing the handler
// leaves the channel unanswered, which hangs rather than throws.
//
// Checked against what it guards rather than assumed: with `flutter_svg` held
// at 2.3.2 both cases fail on a rejection reaching the zone, and the first on
// its request count too; with `vector_graphics` held at 1.2.2 the second fails
// on the zone. Neither change fails `svg_load_failure_test.dart` or
// `icon_rasterize_failure_test.dart`.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/icon.dart';

import 'kept_lines.dart';
import 'quiet_log.dart';

/// Answers every asset with "not found", one microtask late, and counts the
/// requests for [fragment].
int Function() _failAssetsLater(WidgetTester tester, String fragment) {
  var hits = 0;
  tester.binding.defaultBinaryMessenger.setMockMessageHandler(
    'flutter/assets',
    (message) async {
      if (utf8.decode(message!.buffer.asUint8List()).contains(fragment)) {
        hits++;
      }
      return null;
    },
  );
  return () => hits;
}

/// Pumps [child] and lets its load settle, silenced: a failed load is recorded
/// at `warning`, which prints a full stack, and nothing here reads the console.
Future<void> _pump(WidgetTester tester, Widget child, {Key? key}) =>
    quietlyAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(key: key, child: child),
        ),
      );
      await tester.pumpAndSettle();
    });

void main() {
  setUp(recordKeptLines);

  testWidgets('a sized QIcon keeps the failure, and a second one retries', (
    tester,
  ) async {
    const asset = 'assets/icons/async-missing-qicon.svg';
    final hits = _failAssetsLater(tester, 'async-missing-qicon');
    const icon = QIcon(asset: asset, color: Colors.red, size: 24);

    await _pump(tester, icon);

    expect(keptAbout('[QIconCache] rasterize failed'), isNotEmpty);

    await _pump(tester, icon, key: const ValueKey('second'));

    // The channel, not the log: a second record is deliberately suppressed
    // (`icon_rasterize_failure_test.dart` pins that), so only the request count
    // shows the load ran again. One means `flutter_svg` handed the second
    // widget the first one's rejected future - the #513 latch.
    expect(
      hits(),
      2,
      reason: 'a failed load must not stay cached as the answer for the asset',
    );
  });

  testWidgets('QSvg keeps the failure', (tester) async {
    const asset = 'assets/icons/async-missing-qsvg.svg';
    _failAssetsLater(tester, 'async-missing-qsvg');

    await _pump(tester, const QSvg(asset, width: 24, height: 24));

    expect(keptAbout('[QIconCache] load failed'), isNotEmpty);
  });
}
