// The Ultralight-C recovery page, through the widget tree.
//
// The part worth a widget test is the progress display, because it is the
// answer to "is this doing anything" on a job that can sit at one percentage
// for a minute: four blocks of hex, the one being searched for scrambling, the
// ones found readable, the ones to come dotted. A controller test cannot see
// any of that, and it is exactly the sort of thing that regresses silently into
// four dotted blocks that never change.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/ulc/ulc_files.dart';
import 'package:qunleashed/pages/tools/ulc/ulc_page.dart';
import 'package:qunleashed/pages/tools/ulc/ulc_recoverer.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/progress_throttle.dart';
import 'package:qunleashed/theme/theme.dart';

import 'ulc_fakes.dart';

Widget _app(UlcFakeClient client, UlcRecoverer engine) => MaterialApp(
  localizationsDelegates: L10n.localizationsDelegates,
  supportedLocales: L10n.supportedLocales,
  theme: _pageTheme,
  home: UlcPage(
    client: client,
    recoverer: engine,
    // No floor: these tests emit progress faster than real time, and
    // `ProgressThrottle` reads a real `Stopwatch` that pumping cannot advance.
    throttle: ProgressThrottle(minInterval: Duration.zero),
  ),
);

/// Built once: a `ThemeData` per test is one construction per test where one
/// for the suite does. Not optional - the page reads the app's colour
/// extension, so a bare `MaterialApp` renders as a null check on a missing
/// theme.
final _pageTheme = buildAppTheme(Brightness.dark, const Color(0xFFFF8A00));

/// The hex a key block shows, for each of the four.
///
/// Callers index this by segment number, so the count is checked here rather
/// than in each of them: a fifth `Text` anywhere on the page that happens to be
/// eight hex characters would shift every index and the assertions would
/// compare the wrong block while still passing for some of them.
List<String> _blocks(WidgetTester tester) {
  final blocks = tester
      .widgetList<Text>(find.byType(Text))
      .map((t) => t.data ?? '')
      .where(
        (text) =>
            text.length == ulcSegmentBytes * 2 &&
            RegExp(r'^[0-9A-F.\-]+$').hasMatch(text),
      )
      .toList();
  expect(
    blocks,
    hasLength(ulcSegments),
    reason: 'one block per key segment, and nothing else that looks like one',
  );
  return blocks;
}

/// Starts a search and drives [engine] to the state the key display exists
/// for: two segments found, the third being searched for, the fourth to come.
///
/// Leaves the search running - the caller finishes it with `finishFound()` or
/// `finishStopped()`, which is what makes these tests independent of timing.
Future<void> _runToThirdStep(
  WidgetTester tester,
  GatedUlcRecoverer engine,
) async {
  await tester.tap(find.text('Recover the key'));
  await tester.pump();
  await engine.started;

  for (var step = 0; step < 2; step++) {
    engine.emitProgress(step, 0.4);
    engine.emitSegment(step);
  }
  engine.emitProgress(2, 0.25);
  await tester.pump();
}

Future<UlcFakeClient> _openCard(
  WidgetTester tester,
  UlcRecoverer engine,
) async {
  final client = UlcFakeClient()..files[ulcFixturePath] = ulcFixtureFile;
  await tester.pumpWidget(_app(client, engine));
  await tester.pumpAndSettle();
  await tester.tap(find.text(ulcFixtureUidHex));
  await tester.pumpAndSettle();
  return client;
}

void main() {
  testWidgets('lists the erased cards and opens one', (tester) async {
    await _openCard(tester, FakeUlcRecoverer());

    expect(find.text(ulcFixtureUidHex), findsOneWidget);
    expect(find.text(UlcChip.uscuidV1.label), findsOneWidget);
    expect(find.text(UlcLfsr.mifareClassic.label), findsOneWidget);
  });

  testWidgets('shows four dotted blocks before anything is searched for', (
    tester,
  ) async {
    await _openCard(tester, FakeUlcRecoverer());

    expect(_blocks(tester), List.filled(ulcSegments, '........'));
  });

  testWidgets('shows found, searching and pending blocks while it runs', (
    tester,
  ) async {
    final engine = GatedUlcRecoverer();
    await _openCard(tester, engine);
    await _runToThirdStep(tester, engine);

    final blocks = _blocks(tester);
    expect(blocks, hasLength(ulcSegments));

    // The two the walk finishes first, by the real permutation rather than by
    // index: the steps run from the most-erased nonce backwards.
    final firstTwo = [
      for (final step in [0, 1]) ulcSegmentForWiped[ulcStepOrder[step]],
    ];
    for (final segment in firstTwo) {
      expect(
        blocks[segment],
        _hexOf(segment),
        reason: 'segment $segment is found and should read as itself',
      );
    }

    final searching = ulcSegmentForWiped[ulcStepOrder[2]];
    expect(
      blocks[searching],
      isNot('........'),
      reason: 'the one being searched for scrambles rather than sitting dotted',
    );
    expect(blocks[searching], isNot(_hexOf(searching)));

    final pending = ulcSegmentForWiped[ulcStepOrder[3]];
    expect(blocks[pending], '........');

    engine.finishFound();
    await tester.pumpAndSettle();
  });

  testWidgets('the scrambling block keeps changing', (tester) async {
    // The whole point of it. A timer that never fires leaves a static block of
    // hex that reads as a found segment in the wrong colour.
    final engine = GatedUlcRecoverer();
    await _openCard(tester, engine);
    await _runToThirdStep(tester, engine);

    final searching = ulcSegmentForWiped[ulcStepOrder[2]];
    final seen = <String>{};
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 80));
      seen.add(_blocks(tester)[searching]);
    }

    expect(
      seen.length,
      greaterThan(1),
      reason: 'the block is rerolled on a timer while a search is running',
    );

    engine.finishFound();
    await tester.pumpAndSettle();
  });

  // Movement is asserted in `ulc_controller_test.dart`, where the throttle can
  // be injected without a floor; `ProgressThrottle` reads a real `Stopwatch`,
  // so a widget test cannot advance it by pumping. What is checked here is that
  // the bars read the figures rather than spinning.
  testWidgets('the progress bars are determinate and read the figures', (
    tester,
  ) async {
    final engine = GatedUlcRecoverer();
    await _openCard(tester, engine);
    await _runToThirdStep(tester, engine);

    final bars = tester
        .widgetList<LinearProgressIndicator>(
          find.byType(LinearProgressIndicator),
        )
        .toList();

    expect(bars, hasLength(2), reason: 'one for the step, one overall');
    // Determinate, not a spinner: a job this long with an indeterminate bar is
    // the thing this page exists to avoid.
    expect(bars.every((bar) => bar.value != null), isTrue);
    expect(bars[0].value, closeTo(0.25, 0.001));
    expect(bars[1].value, closeTo(2.25 / ulcSegments, 0.001));

    engine.finishFound();
    await tester.pumpAndSettle();
  });

  testWidgets('a finished run shows the key, what it is not, and Send', (
    tester,
  ) async {
    await _openCard(tester, FakeUlcRecoverer());

    await tester.tap(find.text('Recover the key'));
    await tester.pumpAndSettle();

    expect(find.text('Key recovered'), findsOneWidget);
    expect(find.text(ulcFixtureKeyHex), findsOneWidget);
    // The parity note has to be next to the number: a user who writes this down
    // as the card's key and compares it with a dump will find it does not
    // match.
    expect(
      find.textContaining('lowest bit of every byte is clear'),
      findsOneWidget,
    );
    expect(find.text('Send to the Flipper'), findsOneWidget);
  });

  testWidgets('Send writes the restore file and reports the dictionary', (
    tester,
  ) async {
    final client = await _openCard(tester, FakeUlcRecoverer());

    await tester.tap(find.text('Recover the key'));
    await tester.pumpAndSettle();
    // Scrolled to first: the result card pushes the button past the bottom of
    // an 800x600 test viewport, and a tap at an offset outside the render tree
    // silently does nothing.
    await tester.ensureVisible(find.text('Send to the Flipper'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send to the Flipper'));
    await tester.pumpAndSettle();

    expect(
      client.files['$ulcRestoreDir/$ulcFixtureName'],
      contains('Key: 92 1A AC 16'),
    );
    expect(find.textContaining(ulcRestoreDir), findsOneWidget);
    expect(find.text('Added to the Ultralight-C dictionary'), findsOneWidget);
    // And the way back is on the device, not in the app.
    expect(find.textContaining('Finish Key Recovery'), findsOneWidget);
  });

  testWidgets('a dropped link disables everything that writes', (tester) async {
    // The rows on screen were listed over a link; a path means nothing against
    // a different device. `canAct` is the only thing between a recovered key
    // and the wrong Flipper, and until this test the Save button's own
    // `!controller.canAct` could be deleted with the suite staying green.
    final client = await _openCard(tester, FakeUlcRecoverer());
    await tester.tap(find.text('Recover the key'));
    await tester.pumpAndSettle();

    // The link goes away and the rows are listed again. A binding taken while
    // connected is alive by construction - `FlipperSessionBinding.to` is
    // documented as always alive - so a link that went away is the unbound
    // shape, which is what this client answers with once disconnected. The
    // key stays on screen across a re-listing, so this is the state worth
    // looking at: a recovered key with nowhere to send it.
    client.connected = false;
    await tester.tap(find.byTooltip('Refresh'));
    await tester.pumpAndSettle();

    expect(find.textContaining('no longer connected'), findsOneWidget);
    await tester.ensureVisible(find.text('Send to the Flipper'));
    await tester.pumpAndSettle();
    final send = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Send to the Flipper'),
    );
    expect(send.onPressed, isNull);
  });

  testWidgets('a renamed file is reported as renamed, not as unreadable', (
    tester,
  ) async {
    // `_failureText` routes a refused file through the problem enum, whose null
    // arm falls back to "could not read that file off the Flipper" - a
    // transient-sounding sentence for a file that will never be usable. A
    // renamed one is the case where the difference matters: the app is refusing
    // because cracking it would offer one card's key for another.
    final client = UlcFakeClient()
      ..files['$ulcRecoveryDir/04112233445566.nfc'] = ulcFixtureFile;
    await tester.pumpWidget(_app(client, FakeUlcRecoverer()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('04112233445566'));
    await tester.pumpAndSettle();

    expect(find.textContaining('renamed or copied'), findsOneWidget);
    expect(
      find.textContaining('Could not read that file'),
      findsNothing,
      reason: 'which would send the user to check the cable and the SD card',
    );
  });

  testWidgets('an all-zero answer is refused with its own sentence', (
    tester,
  ) async {
    // The one answer that is honest and useless: an erased card accepts a zero
    // key and proves it, so the firmware would delete the challenge file as
    // though the real key had come home. Before this it was reported as "could
    // not write the restore file - try again".
    await _openCard(tester, FakeUlcRecoverer(key: List.filled(ulcKeyBytes, 0)));

    await tester.tap(find.text('Recover the key'));
    await tester.pumpAndSettle();

    expect(find.textContaining('key of all zeros'), findsOneWidget);
    expect(find.text('Send to the Flipper'), findsNothing);
    expect(find.textContaining('try again'), findsNothing);
  });

  testWidgets('a card with no known generator says so without blaming it', (
    tester,
  ) async {
    // The app must not tell a user their card is genuine on this evidence: a
    // counterfeit nobody has catalogued answers the same way.
    await _openCard(tester, FakeUlcRecoverer(lfsr: UlcLfsr.none));

    expect(
      find.textContaining('do not match any generator this app knows'),
      findsOneWidget,
    );
    expect(
      find.textContaining('does not prove the card is genuine'),
      findsOneWidget,
    );
  });

  testWidgets('a half-collected card is sent back to the Flipper', (
    tester,
  ) async {
    final client = UlcFakeClient()..files[ulcFixturePath] = ulcPartialFile();
    await tester.pumpWidget(_app(client, FakeUlcRecoverer()));
    await tester.pumpAndSettle();
    await tester.tap(find.text(ulcFixtureUidHex));
    await tester.pumpAndSettle();

    expect(find.textContaining('only part way through'), findsOneWidget);
    // The button is there and refuses: a card mid-collection has no segment
    // with a single unknown, so there is nothing to search. Disabled rather
    // than hidden, so the page reads the same before and after the refusal.
    final start = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Recover the key'),
    );
    expect(start.onPressed, isNull);
  });

  testWidgets('an empty folder says what makes these files', (tester) async {
    await tester.pumpWidget(_app(UlcFakeClient(), FakeUlcRecoverer()));
    await tester.pumpAndSettle();

    expect(find.text('No cards waiting on this Flipper'), findsOneWidget);
    expect(find.textContaining('Recover Key'), findsOneWidget);
  });
}

String _hexOf(int segment) => ulcFixtureKey
    .sublist(
      segment * ulcSegmentBytes,
      segment * ulcSegmentBytes + ulcSegmentBytes,
    )
    .map((b) => b.toRadixString(16).toUpperCase().padLeft(2, '0'))
    .join();
