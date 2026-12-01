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
// **On the zone, and what this file does not currently prove.** An error
// reaching the zone fails a `testWidgets` case, so if a bump ever brings back
// the unlistened rejection 0.17.2 shipped, this file says so without needing
// an expectation. It does not demonstrate that today: on the pinned 1.2.6 the
// `.ignore()` is in place and `_handleError` swallows into `setState`, so
// removing the builder makes the first case fail on its own expectation and
// produces no zone error at all. An earlier version of this header claimed the
// rejection was the failure mechanism, which was wrong on the pinned
// version - in the one file whose header invokes CLAUDE.md's four-tests
// warning.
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

void main() {
  setUp(recordKeptLines);

  testWidgets('a missing asset is kept at warn, naming the asset', (
    tester,
  ) async {
    const asset = 'assets/icons/no-such-svg-asset.svg';

    await _pumpSvg(tester, asset);

    final failures = keptAbout('[QIconCache] load failed');
    // `isNotEmpty` and not `hasLength(1)`: `LogService` folds a consecutive
    // identical body, so a count here cannot tell "said once" from "said
    // twice". The once-per-label property is pinned by the case below, which
    // reads a channel the fold does not touch.
    expect(failures, isNotEmpty);
    expect(failures.first, contains('asset=$asset'));
    expect(
      keptLevelOf(failures.first),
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
    expect(
      keptAbout('[QIconCache] load failed'),
      isNotEmpty,
      reason: 'the first one is kept',
    );

    clearKeptLines();

    // A second widget for the same asset, after the first has failed. The
    // bound is `_recorded`, which `flutter_test_config.dart` clears between
    // tests and nothing clears within one.
    await _pumpSvg(tester, asset, key: const ValueKey('second'));

    expect(
      keptAbout('[QIconCache] load failed'),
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
    //
    // **What this case does not cover**, measured rather than assumed: it
    // passes with the `errorBuilder` removed entirely, because the branch
    // `vector_graphics` falls to without one renders the same
    // `SizedBox(width, height)`. So it pins the fallback's *shape* - a
    // `SizedBox.shrink()` here fails this case and nothing else - and says
    // nothing about whether the builder runs. The cases above are what cover
    // that.
    final box = tester.widget<SizedBox>(
      find.descendant(of: find.byType(QSvg), matching: find.byType(SizedBox)),
    );
    expect(box.width, 32);
    expect(box.height, 18);
  });

  testWidgets('the rasterize and load records of one asset do not suppress '
      'each other', (tester) async {
    const asset = 'assets/icons/both-paths-for-one-asset.svg';

    // The two paths share `_recorded`, so the keys have to stay distinct: a
    // sized `QIcon` goes through the rasterize path and a `QSvg` through the
    // load path, and an asset can appear both ways across the app.
    //
    // This is the case a review found missing, by mutation: changing the load
    // key from `(label, null)` to `(label, 72)` - a collision with a rasterize
    // at the harness's device pixel ratio - left every other case in the three
    // failure files green, so nothing was holding the property its own comment
    // argued for.
    await quietlyAsync(() async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Center(
            child: Column(
              children: [
                QIcon(asset: asset, color: Colors.red, size: 24),
                QSvg(asset, width: 24, height: 24, color: Colors.red),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    });

    expect(
      keptAbout('[QIconCache] rasterize failed'),
      isNotEmpty,
      reason: 'the sized QIcon records through _record',
    );
    expect(
      keptAbout('[QIconCache] load failed'),
      isNotEmpty,
      reason:
          'and the QSvg records through _recordLoad - if one of these is '
          'empty the two keys have collided and one failure was swallowed',
    );
  });

  testWidgets('an element that swaps a loaded asset for a broken one keeps '
      'painting the old glyph, and nothing is recorded', (tester) async {
    // Both halves are asserted below. The first was only in the title until a
    // review pointed out that a name claiming more than its body is the
    // failure mode this file's header is about.
    Future<void> show(String asset) async {
      await quietlyAsync(() async {
        await tester.pumpWidget(
          MaterialApp(home: Center(child: QSvg(asset, width: 24, height: 24))),
        );
        await tester.pumpAndSettle();
      });
    }

    // A real asset first, so the element has a picture, then a missing one at
    // the same position so the element is updated rather than replaced.
    await show('assets/ic/fileformat/js.svg');
    await show('assets/ic/fileformat/no-such-icon-for-the-swap-case.svg');

    // **This is a blind spot, asserted so that it is known rather than
    // discovered.** `vector_graphics` keeps `_pictureData` when a load fails -
    // `_handleError` sets `_error` and does not clear the picture - and its
    // `build` tests `pictureInfo != null` first, so the `errorBuilder` branch
    // is never reached. The widget goes on painting the previous glyph and the
    // record never happens.
    //
    // It matters for the call sites whose asset is computed rather than
    // constant: the device body in `flipper_mockup.dart` has four variants in
    // one element and swaps on theme and connection state, `_assetForPin` in
    // the archive map picks per pin, and `info_hint.dart` interpolates. Drop
    // one of those from `pubspec.yaml` and a user toggling the theme sees the
    // wrong body with nothing said anywhere.
    //
    // Not fixable from here: there is no hook between the stored error and the
    // branch that ignores it. #510 is the follow-up.
    // The old glyph, which is the half the name claims first. `FittedBox` is
    // wrapped around the child only on the `pictureInfo != null` branch, so
    // finding one is evidence the widget is still painting a picture rather
    // than a fallback box - and this is also the assertion that flips if
    // `vector_graphics` starts clearing its picture on error.
    expect(
      find.descendant(of: find.byType(QSvg), matching: find.byType(FittedBox)),
      findsOneWidget,
    );

    // **This `isEmpty` is safe for a reason worth stating**, because a negative
    // assertion usually is not: the first asset is real, so if it ever stops
    // loading *that* failure is recorded, this list is non-empty, and the case
    // fails loudly instead of passing vacuously. The arrangement checks
    // itself.
    expect(
      keptAbout('[QIconCache] load failed'),
      isEmpty,
      reason:
          'if this starts failing, vector_graphics has begun clearing its '
          'picture on error - which is the fix, and this expectation plus the '
          'paragraph above should be replaced by the positive assertion',
    );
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
    final failures = keptAbout('[QIconCache] load failed');
    expect(failures, isNotEmpty);
    expect(failures.first, contains('asset=$asset'));
  });
}
