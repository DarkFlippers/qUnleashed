import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/open_url.dart';
import 'package:qunleashed/services/logging.dart';

import 'kept_lines.dart';

/// Opening a link, and what it says when nothing opens.
///
/// There is no failure state on screen for this: the user taps a link and the
/// app carries on as though nothing was tapped. The in-app view falls back to
/// the external browser and the external browser falls back to nothing, so the
/// last of those catches is the end of the line and used to keep no record of
/// it. ADR 0008.
const _channel = MethodChannel('plugins.flutter.io/url_launcher');
const _url = 'https://example.invalid/help';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(recordKeptLines);

  /// Answers the launcher channel. [fails] is a platform that cannot open a
  /// browser at all - no handler, no default app, a locked-down device.
  /// [opens] false is one that says so by answering false instead, as Windows
  /// does when no program is registered for the link.
  void launcher({required bool fails, bool opens = true}) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          if (fails) {
            throw PlatformException(code: 'no browser');
          }
          return opens;
        });
  }

  setUp(() {
    clearKeptLines();
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, null);
    });
  });

  /// Taps a link from a real tree, because `openUrl` takes a context.
  ///
  /// The platform is put back before the body ends rather than in a teardown:
  /// the test framework checks the foundation debug variables between the two
  /// and fails the case if one is still set.
  Future<void> tap(
    WidgetTester tester,
    TargetPlatform platform, {
    String url = _url,
  }) async {
    debugDefaultTargetPlatformOverride = platform;
    try {
      late BuildContext ctx;
      await tester.pumpWidget(
        Builder(
          builder: (c) {
            ctx = c;
            return const SizedBox();
          },
        ),
      );
      await openUrl(ctx, url);
      await tester.pump();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  group('a link that will not open', () {
    // Android and iOS try the in-app view first and fall through to the
    // external browser. Both are gone here, which is the case that leaves the
    // screen looking like the tap never happened.
    testWidgets('is reported where the in-app view is tried first', (
      tester,
    ) async {
      launcher(fails: true);

      await tap(tester, TargetPlatform.android);

      expect(keptAbout(_url), hasLength(1));
    });

    // Desktop goes straight to the external browser, so the same failure
    // arrives through a different path.
    testWidgets('is reported where there is no in-app view', (tester) async {
      launcher(fails: true);

      await tap(tester, TargetPlatform.windows);

      expect(keptAbout(_url), hasLength(1));
    });

    // `launchUrl` answering false is a failure too, though nothing throws.
    testWidgets('is reported when the launcher says no without throwing', (
      tester,
    ) async {
      launcher(fails: false, opens: false);

      await tap(tester, TargetPlatform.windows);

      final said = keptAbout('no application opened $_url');
      expect(said, hasLength(1));
      expect(keptLevelOf(said.single), KeptLevel.warning);
    });

    // The fallback is the point: reporting the in-app attempt as well would
    // put two lines up for one tap, on every platform that has one.
    testWidgets('is reported once, not once per attempt', (tester) async {
      launcher(fails: true);

      await tap(tester, TargetPlatform.android);

      expect(keptAbout('[OpenUrl]'), hasLength(1));
    });
  });

  testWidgets('a link that opens says nothing', (tester) async {
    launcher(fails: false);

    await tap(tester, TargetPlatform.android);

    expect(keptAbout('[OpenUrl]'), isEmpty);
  });

  // What the iOS notification about a new version carries. The in-app view takes
  // only web addresses, so this one goes to the system, which opens the App
  // Store.
  testWidgets('an App Store link goes to the system on iOS', (tester) async {
    final opened = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          opened.add(call);
          return true;
        });

    const link = 'itms-apps://apps.apple.com/app/id1';
    await tap(tester, TargetPlatform.iOS, url: link);

    final launched = opened.singleWhere((call) => call.method == 'launch');
    expect(launched.arguments, containsPair('url', link));
    expect(launched.arguments, containsPair('useSafariVC', false));
    expect(keptAbout('[OpenUrl]'), isEmpty);
  });

  // Desktop opens through the external launcher alone, which is where the
  // answer is read: one that says yes must not be reported either.
  testWidgets('a link that opens on desktop says nothing', (tester) async {
    launcher(fails: false);

    await tap(tester, TargetPlatform.windows);

    expect(keptAbout('[OpenUrl]'), isEmpty);
  });

  // Nothing is attempted and nothing is reported - there is no failure here,
  // only a caller with nothing to open.
  testWidgets('an empty url is not a failure', (tester) async {
    launcher(fails: true);

    await tap(tester, TargetPlatform.android, url: '');

    expect(keptAbout('[OpenUrl]'), isEmpty);
  });
}
