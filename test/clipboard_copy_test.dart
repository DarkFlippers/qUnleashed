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
import 'package:qunleashed/services/storage/paths.dart';
import 'package:qunleashed/theme/theme.dart';

import 'documents_root_fakes.dart';
import 'fake_system_clipboard.dart';
import 'kept_lines.dart';
import 'pump_until.dart';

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

  // The half of the Binder cap this change turned into a success: the
  // refusal above is what the write does with the text, and what it does
  // with too much of it is now a file the paste target fetches.
  testWidgets(
    'text over the inline cap rides as a file, and the file is there',
    (tester) async {
      final temp = useTempRoot();
      useStubPathProvider(StubPathProvider(temporary: temp.path));
      final clipboard = FakeSystemClipboard();
      final big = 'x' * (kMaxInlineClipboardBytes + 1);

      await tester.pumpWidget(wrap(big));
      await tester.tap(find.text('copy'));
      // The copy writes a real file, and the fake clock does not run real
      // I/O to completion, so this waits on slices of the real clock
      // interleaved with pumps - the pattern in `pump_until.dart`. The
      // confirmation toast is part of the waited-for condition because the
      // toast lands in the fake zone after the write, on a pump of its own.
      await runUntil(
        tester,
        () =>
            clipboard.copied != null &&
            find.text(l10nGlobal.commonCopied).evaluate().isNotEmpty,
        reason: 'the file copy landed and confirmed',
      );

      // The write landed, and it landed as a reference rather than the text:
      // what the reference string looks like is platform-coded - a URI on
      // every target but Windows - so the file is found by name, not parsed
      // back out of it.
      expect(clipboard.copied, isNotNull);
      expect(clipboard.copied, isNot(big));
      expect(
        clipboard.copiedName,
        matches(RegExp(r'^qunleashed-copy-\d+\.txt$')),
        reason: 'the paste target is told what to name the file it fetches',
      );

      final dir = io.Directory(
        '${temp.path}${io.Platform.pathSeparator}$kCopiedTempName',
      );
      final files = dir.listSync().whereType<io.File>().toList();
      expect(
        files,
        hasLength(1),
        reason: 'exactly the one file that was copied',
      );
      expect(files.single.readAsStringSync(), big);
      expect(find.text(l10nGlobal.commonCopied), findsOneWidget);
    },
  );

  testWidgets('text at the inline cap still rides as text', (tester) async {
    final temp = useTempRoot();
    useStubPathProvider(StubPathProvider(temporary: temp.path));
    final clipboard = FakeSystemClipboard();
    final atCap = 'x' * kMaxInlineClipboardBytes;

    await tester.pumpWidget(wrap(atCap));
    await tester.tap(find.text('copy'));
    await tester.pump();
    await tester.pump();

    expect(clipboard.copied, atCap, reason: 'the cap is inclusive of the text');
    expect(clipboard.copiedName, isNull);
    final dir = io.Directory(
      '${temp.path}${io.Platform.pathSeparator}$kCopiedTempName',
    );
    expect(
      dir.existsSync(),
      isFalse,
      reason: 'a file was written only when the write could not carry the text',
    );
  });

  testWidgets('a file the copy could not write reports like a refused write', (
    tester,
  ) async {
    // `temporary: null` - the platform names no temporary folder, so the
    // file write throws before any clipboard write is attempted. The one
    // catch in `copyTextToClipboard` has to cover both halves of the copy,
    // or this path would reach the zone unlabelled.
    useStubPathProvider(StubPathProvider());
    recordKeptLines();
    FakeSystemClipboard();
    final big = 'x' * (kMaxInlineClipboardBytes + 1);

    await tester.pumpWidget(wrap(big));
    await tester.tap(find.text('copy'));
    await tester.pump();
    await tester.pump();

    expect(find.text(l10nGlobal.commonCopied), findsNothing);
    final kept = keptAbout(
      '[Clipboard] copying ${big.length} characters failed',
    );
    expect(kept, hasLength(1));
    expect(keptLevelOf(kept.single), KeptLevel.caught);
  });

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
