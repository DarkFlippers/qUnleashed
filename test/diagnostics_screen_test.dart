// The Diagnostics screen, which is now two switches.
//
// This file used to be `log_screen_test.dart` and tested the log list, the
// caution above it, Copy, Clear and refresh. ADR 0013 §1 removed all of that:
// Sentry is the only channel, so there is no in-app history to show, nothing
// to copy into an issue and nothing to clear. What is left is the switch that
// decides whether anything is reported at all, which is the whole screen.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/cardlist.dart';
import 'package:qunleashed/pages/option/diagnostics_scope.dart';
import 'package:qunleashed/pages/option/pages/diagnostics.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/telemetry/settings.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'diagnostics_prefs.dart';
import 'refusing_prefs.dart';
import 'view_size.dart';

/// The switch the screen draws, fresh per test.
///
/// Returned through a variable rather than passed back, because the tests that
/// drive the switch want to read it after a tap.
DiagnosticsSettings? lastSettings;

/// Pumps the page over settings that have been read.
///
/// The page never reads them itself: `Telemetry.start` has done it by the time
/// there is a window. A page pumped over an unread object shows nobody's
/// answer, whatever the store holds.
Future<void> pumpPage(WidgetTester tester) async {
  final settings = lastSettings = DiagnosticsSettings();
  await settings.load();
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
      // The real app mounts this in `MaterialApp.builder` so a pushed route is
      // inside it; here the page *is* the home, so wrapping it is the same
      // scope with less ceremony.
      home: DiagnosticsScope(
        notifier: settings,
        child: const DiagnosticsSettingsPage(),
      ),
    ),
  );
}

/// The `Switch` belonging to the row headed [title].
///
/// `find.byType(Switch)` was enough while there was one row and is ambiguous
/// now - it matched both and every tap threw. Scoped through the row's own
/// `Row`, nearest first, so each case names the switch it means.
///
/// Anchored on `GroupedCard`, the widget `GroupedCardList` wraps each item in,
/// so it survives a `Row` being added inside a tile. `find.ancestor(..., Row)`
/// with `.first` worked too, but would then quietly pick the inner `Row` and
/// go on passing while scoping to the wrong thing.
Finder switchFor(String title) => find.descendant(
  of: find.ancestor(of: find.text(title), matching: find.byType(GroupedCard)),
  matching: find.byType(Switch),
);

/// Where the switch headed [title] is sitting.
///
/// A sibling to [switchFor] because `tester.widget<Switch>(...).value` around
/// it does not fit a line, so every assertion about a switch position was a
/// four-line block.
bool switchValue(WidgetTester tester, String title) =>
    tester.widget<Switch>(switchFor(title)).value;

void main() {
  setUp(() {
    // Somebody who said yes, because that is who has both rows to look at.
    SharedPreferences.setMockInitialValues(answeredYes);
  });

  testWidgets('is off for who said no, with no replay row under it', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(answeredNo);
    await pumpPage(tester);
    await tester.pumpAndSettle();

    expect(switchValue(tester, l10nGlobal.diagnosticsShareTitle), isFalse);
    expect(find.text(l10nGlobal.diagnosticsReplayTitle), findsNothing);
  });

  testWidgets('is on for who said yes, and says what is never sent', (
    tester,
  ) async {
    await pumpPage(tester);
    await tester.pumpAndSettle();

    expect(find.text(l10nGlobal.diagnosticsShareTitle), findsOneWidget);
    // The claim a user of this app cannot check for themselves, which is why
    // it is on the screen and not only in the ADR.
    expect(find.text(l10nGlobal.diagnosticsShareSubtitle), findsOneWidget);
    expect(switchValue(tester, l10nGlobal.diagnosticsShareTitle), isTrue);
  });

  testWidgets('turning it off moves the switch and the stored value', (
    tester,
  ) async {
    await pumpPage(tester);
    await tester.pumpAndSettle();

    await tester.tap(switchFor(l10nGlobal.diagnosticsShareTitle));
    await tester.pumpAndSettle();

    expect(switchValue(tester, l10nGlobal.diagnosticsShareTitle), isFalse);
    expect(lastSettings!.shareLogs, isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('diagnostics.consent'), isFalse);
  });

  testWidgets('nothing it says is cut off, whatever the size of the text', (
    tester,
  ) async {
    // The end of each is what is never sent and what is hidden. Without it the
    // first one lists keys and captures among what is.
    sizeView(tester, const Size(320, 640));
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpPage(tester);
    await tester.pumpAndSettle();

    for (final said in [
      l10nGlobal.diagnosticsShareSubtitle,
      l10nGlobal.diagnosticsReplaySubtitle,
    ]) {
      final text = find.text(said, skipOffstage: false);
      expect(
        tester.renderObject<RenderParagraph>(text).didExceedMaxLines,
        isFalse,
        reason: said,
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('says so when off did not reach the disk, and only then', (
    tester,
  ) async {
    useRefusingPrefs(answeredYes);
    await pumpPage(tester);
    final warning = find.text(l10nGlobal.diagnosticsOffNotStored);

    for (final title in [
      l10nGlobal.diagnosticsReplayTitle,
      l10nGlobal.diagnosticsShareTitle,
    ]) {
      await tester.tap(switchFor(title));
      await tester.pump();
      await tester.pump();
      // Off for now, which is what was asked for. The next launch is not.
      expect(switchValue(tester, title), isFalse, reason: title);
      expect(warning, findsOneWidget, reason: title);
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      expect(warning, findsNothing);
    }

    await tester.tap(switchFor(l10nGlobal.diagnosticsShareTitle));
    await tester.pump();
    await tester.pump();
    expect(warning, findsNothing, reason: 'on is asked for again by itself');
  });

  testWidgets('a value changed from elsewhere redraws the row', (tester) async {
    // The one-time notice is answered over whatever screen is showing, so the
    // row has to follow the object rather than hold its own copy. A page
    // keeping the value in its own state passes every test above and fails
    // only this one.
    await pumpPage(tester);
    await tester.pumpAndSettle();

    await lastSettings!.setShareLogs(false);
    await tester.pumpAndSettle();

    expect(switchValue(tester, l10nGlobal.diagnosticsShareTitle), isFalse);
  });

  testWidgets('tapping the row is the same as tapping the switch', (
    tester,
  ) async {
    // Both slots go through one `_toggle`, so this is really asserting that
    // the row's `onTap` is wired at all - it is easy to leave a
    // `GroupedCardList` without one and never notice, because the switch still
    // works.
    await pumpPage(tester);
    await tester.pumpAndSettle();

    await tester.tap(find.text(l10nGlobal.diagnosticsShareTitle));
    await tester.pumpAndSettle();

    expect(lastSettings!.shareLogs, isFalse);
  });

  group('the replay row', () {
    testWidgets('is on, and says what is blacked out of it', (tester) async {
      await pumpPage(tester);
      await tester.pumpAndSettle();

      expect(find.text(l10nGlobal.diagnosticsReplayTitle), findsOneWidget);
      // The masks are a promise the code keeps in `options.dart`, and this is
      // the only place the user is told about them.
      expect(find.text(l10nGlobal.diagnosticsReplaySubtitle), findsOneWidget);
      expect(switchValue(tester, l10nGlobal.diagnosticsReplayTitle), isTrue);
    });

    testWidgets('turning it off stores the choice and leaves sharing on', (
      tester,
    ) async {
      await pumpPage(tester);
      await tester.pumpAndSettle();

      await tester.tap(switchFor(l10nGlobal.diagnosticsReplayTitle));
      await tester.pumpAndSettle();

      expect(lastSettings!.shareReplay, isFalse);
      // The two are separate answers, and the subordinate one must not drag
      // the other with it.
      expect(lastSettings!.shareLogs, isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('diagnostics.record_screen'), isFalse);
    });

    testWidgets('goes away when sharing is turned off', (tester) async {
      // Rather than sitting there disabled. With nothing being sent there is
      // nothing for a replay to attach to, and a switch that does nothing is
      // worse than no switch.
      await pumpPage(tester);
      await tester.pumpAndSettle();
      expect(find.text(l10nGlobal.diagnosticsReplayTitle), findsOneWidget);

      await lastSettings!.setShareLogs(false);
      await tester.pumpAndSettle();

      expect(find.text(l10nGlobal.diagnosticsReplayTitle), findsNothing);
    });

    testWidgets('comes back where the user left it', (tester) async {
      // The value survives the row being hidden, so turning sharing back on
      // does not quietly re-enable a replay somebody switched off.
      await pumpPage(tester);
      await tester.pumpAndSettle();
      await lastSettings!.setShareReplay(false);
      await tester.pumpAndSettle();

      await lastSettings!.setShareLogs(false);
      await tester.pumpAndSettle();
      await lastSettings!.setShareLogs(true);
      await tester.pumpAndSettle();

      expect(switchValue(tester, l10nGlobal.diagnosticsReplayTitle), isFalse);
    });

    testWidgets('tapping its row is the same as tapping its switch', (
      tester,
    ) async {
      // The `onTap` is keyed by row now, so the two rows can and did route to
      // the same switch - this is what catches that.
      await pumpPage(tester);
      await tester.pumpAndSettle();

      await tester.tap(find.text(l10nGlobal.diagnosticsReplayTitle));
      await tester.pumpAndSettle();

      expect(lastSettings!.shareReplay, isFalse);
      expect(lastSettings!.shareLogs, isTrue);
    });

    testWidgets('is not offered where replay cannot record', (tester) async {
      // Replay is native-backed and `ReplayIntegration` gates on
      // `supportsReplay`, so the four desktop targets record nothing
      // whatever the rate says. Offering the switch there promises a
      // recording that never happens, in the one screen where a false
      // statement costs the most - and tapping it used to tear the SDK down
      // and back up to apply a rate no recorder would read, paying a
      // synchronous `sentry_close()` to do it.
      //
      // A `variant` and not a `setUp`: `testWidgets` asserts every
      // foundation debug variable is unset by the end of the body, so an
      // override held across the test fails it. The variant brackets the
      // body properly. Every other case here needs no variant because a
      // widget test already runs as Android.
      await pumpPage(tester);
      await tester.pumpAndSettle();

      expect(find.text(l10nGlobal.diagnosticsShareTitle), findsOneWidget);
      expect(find.text(l10nGlobal.diagnosticsReplayTitle), findsNothing);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  });

  testWidgets('nothing offers to copy or clear a log any more', (tester) async {
    // The screen's whole former purpose. Asserted rather than assumed, because
    // leaving one of these behind would be a button that reads from a buffer
    // that no longer exists.
    await pumpPage(tester);
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.copy_all_outlined), findsNothing);
    expect(find.byIcon(Icons.delete_outline), findsNothing);
    expect(find.byIcon(Icons.refresh), findsNothing);
  });
}
