// An SVG that will not load is kept once, at the level its cause earns, and
// renders the box it was asked for rather than nothing.
//
// The sibling of `icon_rasterize_failure_test.dart`, for the other path. That
// file covers `QIcon` with a `size`, which goes through
// `_RasterIconCache.resolve` and fails out of a rasterize. This one covers
// `QSvg` - which `QIcon`'s unsized branch now is - where `flutter_svg` reads
// the bytes itself and the failure arrives in an `errorBuilder`.
//
// **What this is pinning, and why a guard was not enough.** `errorBuilder` is
// optional, and with it null `vector_graphics` stores the error in state and
// its `build` reads that state only when a builder exists: the picture is
// absent and nothing is written down, in any build. The guard test stops a new
// call site omitting the builder; this stops the builder that is there from
// being changed into one that renders a fallback and records nothing, which
// would pass the guard and lose the half that matters.
//
// **Why an uncaught rejection fails this file rather than being asserted on.**
// `testWidgets` reports an error from its zone as a failure, so "does not
// reach the zone" needs no expectation - with the builder removed the first
// case fails on the rejection itself. That mattered on 0.17.2, which shipped
// `vector_graphics` 1.2.2: its `_loadPicture` left the future its
// `whenComplete` returns unlistened, so the same rejection also went to
// `PlatformDispatcher.onError` and was filed as a fatal crash once per paint
// (QUNLEASHED-2X and -2W, 406 events, three Windows machines). 1.2.6 added the
// `.ignore()`; if a future bump takes it away again, this file says so.
//
// **The level assertions are the point of the file, not decoration.** Both
// halves were checked against a build with `errorBuilder` removed rather than
// assumed, because CLAUDE.md's standing warning is that four tests in this
// repository have passed on a mechanism other than the one they named.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/icon.dart';
import 'package:qunleashed/services/logging.dart';

import 'kept_lines.dart';
import 'quiet_log.dart';

/// Pumps one [QSvg] and lets its load settle.
Future<void> _pumpSvg(
  WidgetTester tester,
  String asset, {
  double? width,
  double? height,
  Key? key,
}) async {
  // Silenced, not captured: a failed load is recorded at `warning`, which
  // prints a full stack in a talking build, and four cases of that is a few
  // thousand lines of noise on a green run. Nothing here asserts on the
  // console - `keptLines` is the channel under test.
  await quietlyAsync(() async {
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          key: key,
          child: QSvg(asset, width: width, height: height, color: Colors.red),
        ),
      ),
    );
    await tester.pumpAndSettle();
  });
}

/// The `[QIconCache] load failed` lines kept so far.
Iterable<String> get _failures =>
    keptLines.where((line) => line.contains('[QIconCache] load failed'));

void main() {
  setUp(recordKeptLines);

  testWidgets('a missing asset is kept at warn, naming the asset', (
    tester,
  ) async {
    const asset = 'assets/icons/no-such-svg-asset.svg';

    await _pumpSvg(tester, asset);

    final failures = _failures.toList();
    // `isNotEmpty` and not `hasLength(1)`: `LogService` folds a consecutive
    // identical body, so a count here cannot tell "said once" from "said
    // twice". The once-per-label property is pinned by the case below, which
    // reads a channel the fold does not touch.
    expect(failures, isNotEmpty);
    expect(failures.first, contains('asset=$asset'));
    expect(
      keptLevels[keptLines.indexOf(failures.first)],
      KeptLevel.warning,
      reason:
          'an asset the bundle does not hold is a packaging defect with an '
          'owner - permanent, and the same for every user - so it alerts, '
          'which is the same choice _RasterIconCache._record makes for the '
          'rasterize path and the same discriminator reads it',
    );
  });

  testWidgets('the same asset is recorded once, not once per widget', (
    tester,
  ) async {
    const asset = 'assets/icons/recorded-once-on-load.svg';

    await _pumpSvg(tester, asset);
    expect(_failures, isNotEmpty, reason: 'the first one is kept');

    clearKeptLines();

    // A second widget for the same asset, after the first has failed. The
    // bound is `_recorded`, which `flutter_test_config.dart` clears between
    // tests and nothing clears within one.
    await _pumpSvg(tester, asset, key: const ValueKey('second'));

    expect(
      _failures,
      isEmpty,
      reason:
          'a permanent failure costs one line, not one per widget per '
          'rebuild - ADR 0013 section 5. clearKeptLines resets the fold too, '
          'so an empty list here is a record that was never made rather than '
          'one LogService folded away',
    );
  });

  testWidgets('a failed load renders the box it was asked for', (tester) async {
    const asset = 'assets/icons/also-missing-on-load.svg';

    await _pumpSvg(tester, asset, width: 32, height: 18);

    // Keeps its place in the layout rather than collapsing, which is what the
    // sized `QIcon` branch does on failure too. What a failed icon *should*
    // show is #441 item 3 and is still open; this asserts today's behaviour so
    // that changing it has to be deliberate.
    final box = tester.widget<SizedBox>(
      find.descendant(of: find.byType(QSvg), matching: find.byType(SizedBox)),
    );
    expect(box.width, 32);
    expect(box.height, 18);
  });

  testWidgets('QIcon with no size goes through QSvg and is kept once', (
    tester,
  ) async {
    const asset = 'assets/icons/unsized-qicon.svg';

    await quietlyAsync(() async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Center(
            child: QIcon(asset: asset, color: Colors.red),
          ),
        ),
      );
      await tester.pumpAndSettle();
    });

    // The branch this change was filed for. Before #506 it was a bare
    // `SvgPicture.asset` four lines from the guarded one, so a missing asset
    // here recorded nothing while the sized branch recorded once.
    expect(find.byType(QSvg), findsOneWidget);
    final failures = _failures.toList();
    expect(failures, isNotEmpty);
    expect(failures.first, contains('asset=$asset'));
  });
}
