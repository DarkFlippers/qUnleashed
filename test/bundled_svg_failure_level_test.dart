// A bundled SVG that will not parse is a packaging defect, and alerts; a
// bundled one the machine would not process is not, and is only kept. #512.
//
// The rasterize path used to pick its level from the error's type. The asset
// bundle throws `FlutterError` for a file it does not hold, which alerted; the
// parser throws an `XmlParserException` for one cut off mid-tag, an
// `Exception` just like `dart:ui`'s surface refusal, and was kept at `caught`.
// A truncated `.svg` shipped after a bad merge is permanent and the same for
// every user, so it now alerts like a missing one: `_rasterize` marks a
// failure of the load apart from everything after it.
//
// The load is not only our file, though. Outside debug builds `flutter_svg`
// parses in an isolate it spawns, and Linux with its working directory gone
// answers `PathNotFoundException` from `Isolate.spawn` for every icon on
// screen - in the field, and kept at `caught` before the mark existed. Under
// `flutter test` the parse runs inline and spawns nothing, so the second case
// throws the field's exception from the asset channel instead: same region,
// same type, and the level is read from the type.
//
// The surface half - a failure past the load stays at `caught` - is in
// `icon_rasterize_failure_test.dart`, which keeps the harness's real assets.
//
// Its own file because the handler replaces the harness's asset mock for the
// rest of the isolate (`svg_async_load_failure_test.dart` has why).
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/icon.dart';
import 'package:qunleashed/services/logging.dart';

import 'kept_lines.dart';
import 'quiet_log.dart';

Future<void> _pumpIcon(WidgetTester tester, String asset) async {
  await quietlyAsync(() async {
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: QIcon(asset: asset, color: Colors.red, size: 24),
        ),
      ),
    );
    await tester.pumpAndSettle();
  });
}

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

    await _pumpIcon(tester, asset);

    final failures = keptAbout('[QIconCache] rasterize failed');
    // `isNotEmpty` and not `hasLength(1)`: `LogService` folds a consecutive
    // identical body, so a count cannot tell "said once" from "said twice".
    expect(failures, isNotEmpty);
    expect(failures.first, contains('asset=$asset'));
    // The parser's own failure: a missing file alerted before this change
    // too, so a line about one would prove nothing.
    expect(failures.first, contains('XmlParserException'));
    // The cause itself is what is reported. The mark only tells the cache
    // where the failure happened.
    expect(failures.first, isNot(contains('BundledAssetFailure')));
    expect(
      keptLevelOf(failures.first),
      KeptLevel.warning,
      reason:
          'an SVG in the bundle that will not parse is a packaging defect '
          'with an owner, exactly as a missing one is; the parser throws '
          'XmlParserException, an Exception like a refused surface, so a type '
          'read kept it at caught',
    );
  });

  testWidgets('a bundled SVG the machine would not process is kept at caught', (
    tester,
  ) async {
    const asset = 'assets/icons/cwd-gone.svg';
    // Thrown synchronously: an `async` closure that only throws is a
    // `Future<Never>`, and the test messenger's own `catchError` handler
    // returns null, which a `Future<Never>` refuses with an ArgumentError that
    // fails the test - the trap CLAUDE.md's `guarded()` note describes.
    tester.binding.defaultBinaryMessenger.setMockMessageHandler(
      'flutter/assets',
      (message) => throw const PathNotFoundException(
        '',
        OSError('No such file or directory', 2),
        'Getting current working directory failed',
      ),
    );

    await _pumpIcon(tester, asset);

    final failures = keptAbout('[QIconCache] rasterize failed');
    expect(failures, isNotEmpty);
    expect(failures.first, contains('asset=$asset'));
    expect(failures.first, contains('PathNotFoundException'));
    expect(
      keptLevelOf(failures.first),
      KeptLevel.caught,
      reason:
          'a working directory that is gone is the machine, not the asset: '
          'nobody here can fix it, and alerting would page once for every '
          'icon on screen',
    );
  });
}
