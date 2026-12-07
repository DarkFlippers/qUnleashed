// Bytes that arrive and will not parse show the placeholder and are kept once.
//
// `SafeNetworkSvg` promises, in its own doc comment, that "exceptions
// (HandshakeException, ClientException) are caught and a placeholder is shown
// instead of propagating as unhandled errors". `_SvgBytesCache._download`
// delivered that for the *download* half and nothing delivered the other one:
// bytes that arrived and would not parse failed inside `vector_graphics`,
// which stores the error in its state and renders it only when an
// `errorBuilder` exists. There was none, so no placeholder appeared and
// nothing was written down in any build.
//
// This is the half worth a file of its own rather than a case in
// `svg_load_failure_test.dart`, for two reasons. The bytes come off the
// network, which makes malformed the likeliest way this widget fails rather
// than a theoretical one - a catalog icon served as an HTML error page is
// enough. And the widget cannot use `QSvg`: it renders downloaded bytes
// through `SvgPicture.memory`, so it holds the only `errorBuilder` outside
// `components/icon.dart`, and `svg_error_builder_guard_test.dart` can see that
// one exists but not what it does.
//
// **No server here, deliberately.** The obvious shape - a loopback
// `HttpServer` serving bad bytes, which is what every other HTTP test in this
// suite uses - does not work from `testWidgets`: real socket I/O does not
// progress inside the fake-async zone, so the fetch started in `initState`
// never completes and `pumpAndSettle` runs to its ten-minute timeout. It was
// written that way first and all three cases failed. `runAsync` with a fixed
// delay or a poll would work and would make the timing load-bearing, so the
// bytes are primed into the cache instead and `fetch` answers without
// touching `AppHttp`. What is left under test is the parse and the builder.
//
// The label is the URL and not an asset path. `_RasterIconCache` already has
// that latitude - its XBM callers pass `fap:$cacheKey` - and it is what makes
// the record readable: "load failed asset=http://..." names the thing that
// needs replacing, which is on a server rather than in the bundle.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/remote_image.dart';
import 'package:qunleashed/services/logging.dart';

import 'kept_lines.dart';
import 'quiet_log.dart';

/// Mounts one [SafeNetworkSvg] for [url] and lets the parse settle.
Future<void> _pump(WidgetTester tester, String url) async {
  // Silenced, not captured: `keptLines` is the channel under test, and a
  // talking build prints each record to the console as well. (This comment
  // used to say the record lands at `warning`; the file asserts `caught`
  // fifty lines down, which is its whole thesis.)
  await quietlyAsync(() async {
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SafeNetworkSvg(
            url: url,
            width: 24,
            height: 24,
            placeholder: const Text('fallback'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  });
}

void main() {
  setUp(() {
    recordKeptLines();
    addTearDown(debugForgetSvgBytes);
  });

  testWidgets('bytes that will not parse show the placeholder', (tester) async {
    // An HTML error page under an SVG content type, which is what a catalog
    // behind a broken proxy actually sends.
    const url = 'https://example.invalid/html-error.svg';
    debugPrimeSvgBytes(url, utf8.encode('<html><body>404</body></html>'));

    await _pump(tester, url);

    expect(
      find.text('fallback'),
      findsOneWidget,
      reason:
          'the placeholder the caller passed, which is what this widget says '
          'it shows for a failure. Before #506 a parse failure rendered an '
          'empty box of the requested size and the caller never knew',
    );
  });

  testWidgets('and the failure is kept once, at caught, naming the URL', (
    tester,
  ) async {
    const url = 'https://example.invalid/not-svg.svg';
    debugPrimeSvgBytes(url, utf8.encode('not an svg at all'));

    await _pump(tester, url);

    final failures = keptAbout('[QIconCache] load failed');
    // `isNotEmpty` and not `hasLength(1)`: `LogService` folds a consecutive
    // identical body, so a count cannot tell "said once" from "said twice".
    // The once-per-URL property is the expectation below, which reads an empty
    // list after the fold has been reset.
    expect(failures, isNotEmpty);
    expect(failures.first, contains('asset=$url'));
    expect(
      keptLevelOf(failures.first),
      KeptLevel.caught,
      reason:
          'caught and not warning, which is the opposite of the level a '
          'missing bundled asset earns, and the split in '
          '_RasterIconCache._keep gets there without being told: the parser '
          'throws StateError("Invalid SVG data"), not a FlutterError, so it '
          'takes the environment branch. That is the right answer on the '
          'merits too - a third-party server returning an HTML error page is '
          'not a packaging defect in this app, is not permanent, and is not '
          'the same for every user, so nobody should be alerted for it. The '
          'asset bundle does throw FlutterError, which is why the same '
          'discriminator sends QSvg to warning (svg_load_failure_test.dart)',
    );

    clearKeptLines();

    await _pump(tester, url);

    expect(
      keptAbout('[QIconCache] load failed'),
      isEmpty,
      reason:
          'once per URL for the life of the process. A grid of catalog tiles '
          'sharing one broken icon re-asks this on every rebuild, which is '
          'the volume ADR 0013 section 5 is about. clearKeptLines resets the '
          'fold too, so an empty list is a record never made rather than one '
          'LogService folded away',
    );
  });

  testWidgets('a URL with a query is named and deduped without it', (
    tester,
  ) async {
    // Catalog URLs carry cache-busters and signed tokens, and the bound keys on
    // the label - so a query left on would make every fetch a distinct key and
    // turn a say-once ledger into a line per attempt, which is the ADR 0013
    // section 5 failure arriving through the one label this app does not
    // choose.
    //
    // This case also exists because the first attempt at stripping was wrong in
    // a way nothing could see: `Uri.replace(query: '', fragment: '')` emits a
    // trailing `?#` for *every* URL, including ones with no query at all. The
    // other cases here assert `contains('asset=$url')`, which a suffixed label
    // satisfies, so only an exact-equality check on a URL that has a query
    // catches it.
    const base = 'https://example.invalid/icon.svg';
    debugPrimeSvgBytes('$base?v=2&sig=abc', utf8.encode('not an svg'));
    debugPrimeSvgBytes('$base?v=3&sig=def', utf8.encode('not an svg'));

    await _pump(tester, '$base?v=2&sig=abc');

    final first = keptAbout('[QIconCache] load failed');
    expect(first, hasLength(1));
    expect(
      first.first,
      contains('asset=$base:'),
      reason:
          'the query is gone and nothing is left in its place - the colon is '
          'the start of the describe() text, so this fails on a trailing ?# '
          'as well as on a surviving query',
    );

    clearKeptLines();

    // A second, different query on the same icon. One label, so the bound has
    // already spent it.
    await _pump(tester, '$base?v=3&sig=def');

    expect(
      keptAbout('[QIconCache] load failed'),
      isEmpty,
      reason:
          'two cache-busted URLs for one icon are one label, or the ledger '
          'grows without limit as the catalog rotates its tokens',
    );
  });

  testWidgets('bytes that do parse render the picture, not the placeholder', (
    tester,
  ) async {
    const url = 'https://example.invalid/good.svg';
    debugPrimeSvgBytes(
      url,
      utf8.encode(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1 1">'
        '<rect width="1" height="1"/></svg>',
      ),
    );

    await _pump(tester, url);

    // The case that stops the three above passing on a widget that shows the
    // placeholder whatever happens - which is what a builder returning
    // `fallback` unconditionally would be, and it would satisfy every other
    // expectation in this file.
    expect(find.text('fallback'), findsNothing);
    expect(keptAbout('[QIconCache] load failed'), isEmpty);
  });
}
