// `copyTextToClipboard`, and the branch that reports a refusal.
//
// This had one test and it was not here: it drove the helper through the Log
// screen's Copy button, in `log_screen_test.dart` and then
// `diagnostics_screen_test.dart`. ADR 0013 §1 removed that button, and the
// test went with the screen - which left the helper's whole reason for
// existing uncovered while six call sites still used it.
//
// The helper's own doc says what that reason is: the five hand-written
// copy-then-confirm blocks it replaced awaited the write inside a discarded
// future, so a `PlatformException` became an unhandled async error and the
// only signal was a toast that never appeared. Android caps a clipboard write
// near a megabyte over its Binder transaction, so the throw is real and
// arrives exactly when the payload is biggest.
import 'dart:io' as io;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/clipboard.dart';
import 'package:qunleashed/services/guarded.dart';
import 'package:qunleashed/components/notification.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/logging.dart';
import 'package:qunleashed/theme/theme.dart';

import 'fake_system_clipboard.dart';
import 'kept_lines.dart';

/// A button that copies, so the helper runs with a real `BuildContext`.
///
/// `showNotification` reaches for `Overlay.of(context, rootOverlay: true)`, so
/// the helper cannot be called against a bare context - it needs to be under a
/// `MaterialApp`, and the tap is the least ceremonious way to get there.
Widget wrap(String text, {String Function(String reason)? failedMessage}) =>
    MaterialApp(
      theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: TextButton(
              onPressed: () => copyTextToClipboard(
                context,
                text,
                failedMessage: failedMessage,
              ),
              child: const Text('copy'),
            ),
          ),
        ),
      ),
    );

void main() {
  installFakeSystemClipboard();

  testWidgets('a refused clipboard says so instead of going quiet', (
    tester,
  ) async {
    // The branch the helper exists for: Android refuses a text over the
    // Binder cap with `TransactionTooLargeException`. Here it is a code with
    // no message, which the toast falls back to.
    FakeSystemClipboard(
      writeFailure: PlatformException(code: 'TransactionTooLargeException'),
    );

    await tester.pumpWidget(wrap('a payload too big to carry'));
    await tester.tap(find.text('copy'));
    // Pumped rather than settled: the toast dismisses itself, and settling
    // runs past its whole lifetime and finds nothing.
    await tester.pump();
    await tester.pump();

    expect(
      find.text(l10nGlobal.commonCopyFailed('TransactionTooLargeException')),
      findsOneWidget,
      reason:
          'the failure names itself, rather than showing no toast at all, '
          'and by its code rather than the whole exception',
    );
    expect(
      find.text(l10nGlobal.commonCopied),
      findsNothing,
      reason: 'and does not claim success',
    );
  });

  // The toast is gone in two seconds; the kept line is what a report has.
  testWidgets('a refusal is kept at caught, with the length', (tester) async {
    recordKeptLines();
    FakeSystemClipboard(
      writeFailure: PlatformException(code: 'denied', message: 'set refused'),
    );

    await tester.pumpWidget(wrap('twelve chars'));
    await tester.tap(find.text('copy'));
    await tester.pump();
    await tester.pump();

    final kept = keptAbout('[Clipboard] copying 12 characters failed');
    expect(kept, hasLength(1));
    expect(keptLevelOf(kept.single), KeptLevel.caught);
    expect(kept.single, contains('set refused'));
  });

  testWidgets("a caller's failure sentence replaces the default", (
    tester,
  ) async {
    FakeSystemClipboard(
      writeFailure: PlatformException(code: 'denied', message: 'set refused'),
    );
    await tester.pumpWidget(
      wrap('text', failedMessage: (reason) => 'too much ($reason)'),
    );

    await tester.tap(find.text('copy'));
    await tester.pump();
    await tester.pump();

    expect(find.text('too much (set refused)'), findsOneWidget);
  });

  testWidgets('a refusal reads as its message, not as the exception', (
    tester,
  ) async {
    FakeSystemClipboard(
      writeFailure: PlatformException(code: 'denied', message: 'set refused'),
    );

    await tester.pumpWidget(wrap('text'));
    await tester.tap(find.text('copy'));
    await tester.pump();
    await tester.pump();

    expect(find.textContaining('set refused'), findsOneWidget);
    expect(find.textContaining('PlatformException'), findsNothing);
  });

  testWidgets('a write that lands confirms it, and carries the text', (
    tester,
  ) async {
    final clipboard = FakeSystemClipboard();

    await tester.pumpWidget(wrap('0.16.0-dev · 108170 · abc1234'));
    await tester.tap(find.text('copy'));
    await tester.pump();
    await tester.pump();

    expect(clipboard.copied, '0.16.0-dev · 108170 · abc1234');
    expect(find.text(l10nGlobal.commonCopied), findsOneWidget);
  });

  test('Android declares the super_clipboard data provider', () {
    final manifest = io.File('android/app/src/main/AndroidManifest.xml')
        .readAsStringSync();
    final provider = RegExp(
      r'<provider\b[^>]*?super_native_extensions\.DataProvider[^>]*>',
      dotAll: true,
    ).firstMatch(manifest)?[0];
    expect(provider, isNotNull);
    expect(
      provider,
      contains(
        r'android:authorities="${applicationId}.SuperClipboardDataProvider"',
      ),
    );
    expect(provider, contains('android:exported="true"'));
    expect(provider, contains('android:grantUriPermissions="true"'));
  });

  testWidgets('text over the Android cap rides lazily as plain text', (
    tester,
  ) async {
    final clipboard = FakeSystemClipboard();
    final big = 'x' * (kMaxInlineClipboardBytes + 1);

    await tester.pumpWidget(wrap(big));
    await tester.tap(find.text('copy'));
    await tester.pump();
    await tester.pump();

    expect(clipboard.copied, isNull, reason: 'the text is not sent inline');
    expect(clipboard.copiedLazyFormat, 'text/plain');
    expect(clipboard.copiedName, isNull);
    expect(find.text(l10nGlobal.commonCopied), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('text at the Android inline cap still rides as text', (
    tester,
  ) async {
    final clipboard = FakeSystemClipboard();
    final atCap = 'x' * kMaxInlineClipboardBytes;

    await tester.pumpWidget(wrap(atCap));
    await tester.tap(find.text('copy'));
    await tester.pump();
    await tester.pump();

    expect(clipboard.copied, atCap, reason: 'the cap is inclusive of the text');
    expect(clipboard.copiedLazyFormat, isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('text over the Android cap stays inline elsewhere', (
    tester,
  ) async {
    final clipboard = FakeSystemClipboard();
    final big = 'x' * (kMaxInlineClipboardBytes + 1);

    await tester.pumpWidget(wrap(big));
    await tester.tap(find.text('copy'));
    await tester.pump();
    await tester.pump();

    expect(clipboard.copied, big);
    expect(clipboard.copiedLazyFormat, isNull);
  }, variant: TargetPlatformVariant.desktop());

  testWidgets('a caller-supplied message replaces the default', (tester) async {
    // Four of the six call sites pass one. A helper that ignored it would pass
    // every other test in this file.
    FakeSystemClipboard();

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => copyTextToClipboard(
                  context,
                  'x',
                  message: 'Seed copied',
                  type: QNotificationType.good,
                ),
                child: const Text('copy'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('copy'));
    await tester.pump();
    await tester.pump();

    expect(find.text('Seed copied'), findsOneWidget);
    expect(find.text(l10nGlobal.commonCopied), findsNothing);
  });

  group('a tapped notification with no action', () {
    /// A notification on screen, and the text it carries.
    ///
    /// `QNotification.show` wants a context under a `MaterialApp` for the
    /// root overlay, and the card reads the app's colour extension - the same
    /// two reasons `wrap` above gives.
    Future<String> showToast(WidgetTester tester) async {
      const message = 'a payload too big to carry';
      late BuildContext ctx;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
          home: Scaffold(
            body: Builder(
              builder: (c) {
                ctx = c;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      // No `onTap`, which is the branch that copies. A notification carrying
      // one runs it instead and never touches the clipboard.
      QNotification.show(ctx, message: message);
      await tester.pump();
      return message;
    }

    // The path `copyTextToClipboard` cannot serve, and so the one place this
    // app still writes the clipboard by hand. The helper reports through a
    // `BuildContext`, and tapping a toast closes it - so by the time a refusal
    // came back there would be no context left to say so through.
    //
    // Which is why the write was dropped rather than handled, and why nothing
    // noticed: `unawaited_futures` fires only inside an `async` body and
    // `InkWell.onTap` is not one, and `unawaited_budget_test.dart` counts
    // `unawaited(...)` sites rather than dropped futures. A refused write
    // reached the zone as an unlabelled `[uncaught]` while the toast closed as
    // if it had worked.
    testWidgets('names a refused write instead of dropping it', (tester) async {
      FakeSystemClipboard(
        writeFailure: PlatformException(code: 'TransactionTooLargeException'),
      );
      final failures = <String>[];
      guardedFailureSink = (what, verb, error, stack) =>
          failures.add('$what $verb: $error');
      addTearDown(() => guardedFailureSink = null);

      final message = await showToast(tester);
      await tester.tap(find.text(message));
      await tester.pump();

      expect(
        tester.takeException(),
        isNull,
        reason: 'the rejection must not reach the zone',
      );
      expect(failures, hasLength(1));
      expect(failures.single, contains('[QNotification]'));
      expect(failures.single, contains('TransactionTooLargeException'));
    });

    testWidgets('and carries the message when it lands', (tester) async {
      // The success half, so the case above cannot pass by never copying at
      // all - which is what a tap handler that lost its clipboard call
      // entirely would look like to the assertions there.
      final clipboard = FakeSystemClipboard();
      final failures = <String>[];
      guardedFailureSink = (what, verb, error, stack) => failures.add(what);
      addTearDown(() => guardedFailureSink = null);

      final message = await showToast(tester);
      await tester.tap(find.text(message));
      await tester.pump();

      expect(clipboard.copied, message);
      expect(failures, isEmpty);
      expect(tester.takeException(), isNull);
    });
  });
}
