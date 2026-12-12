// A bundled SVG that will not parse is a packaging defect, and alerts. #512.
//
// The rasterize path used to pick its level from the error's type. The asset
// bundle throws `FlutterError` for a file it does not hold, which alerted; the
// parser throws a `StateError` for one it cannot read, which was kept at
// `caught` as if `dart:ui` had refused a surface. A truncated `.svg` shipped
// after a bad merge is permanent and the same for every user, so it now alerts
// like a missing one: `_rasterize` marks a failure of the load, which is our
// own bundle, apart from everything after it, which is `dart:ui`.
//
// The other half - a surface failure stays at `caught` - cannot run in a test:
// `picture.toImage` failing inside one aborts the test process
// (`icon_rasterize_failure_test.dart` has why).
//
// Its own file because the handler replaces the harness's asset mock for the
// rest of the isolate (`svg_async_load_failure_test.dart` has why).
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/icon.dart';
import 'package:qunleashed/services/logging.dart';

import 'kept_lines.dart';
import 'quiet_log.dart';

void main() {
  setUp(recordKeptLines);

  testWidgets('a bundled SVG that will not parse is kept at warn', (
    tester,
  ) async {
    const asset = 'assets/icons/truncated-by-a-bad-merge.svg';
    // The file is in the bundle; only its contents are wrong.
    tester.binding.defaultBinaryMessenger.setMockMessageHandler(
      'flutter/assets',
      (message) async {
        final key = utf8.decode(message!.buffer.asUint8List());
        if (!key.contains('truncated-by-a-bad-merge')) return null;
        return ByteData.sublistView(
          utf8.encode('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0'),
        );
      },
    );

    await quietlyAsync(() async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Center(
            child: QIcon(asset: asset, color: Colors.red, size: 24),
          ),
        ),
      );
      await tester.pumpAndSettle();
    });

    final failures = keptAbout('[QIconCache] rasterize failed');
    // `isNotEmpty` and not `hasLength(1)`: `LogService` folds a consecutive
    // identical body, so a count cannot tell "said once" from "said twice".
    expect(failures, isNotEmpty);
    expect(failures.first, contains('asset=$asset'));
    // The parser's failure, and not the bundle's: a missing file alerted
    // before this change too, so a line about one would prove nothing.
    expect(failures.first, isNot(contains('Unable to load asset')));
    // The cause itself is what is reported. The mark only tells the cache
    // where the failure happened.
    expect(failures.first, isNot(contains('BundledAssetFailure')));
    expect(
      keptLevelOf(failures.first),
      KeptLevel.warning,
      reason:
          'an SVG in the bundle that will not parse is a packaging defect '
          'with an owner, exactly as a missing one is; the parser throws '
          'StateError, so a type read kept it at caught',
    );
  });
}
