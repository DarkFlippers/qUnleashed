// ADR 0013 §1's question: that nothing is shared before it is answered, that
// there is no way past it, and that what was tapped is what is stored.
//
// The failures worth holding are the quiet ones. Asked again at every launch
// is the one a user would report. A question that a swipe or Back can close
// without an answer, or one that shares while it is still on the screen, is
// the one that matters and that nobody would.
import 'dart:io' show File;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/open_url.dart';
import 'package:qunleashed/pages/option/diagnostics_notice.dart';
import 'package:qunleashed/pages/option/widgets/ladybird_scene.dart';
import 'package:qunleashed/services/localization/gen/l10n_generated.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/telemetry/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'diagnostics_prefs.dart';
import 'opened_urls.dart';
import 'pump_fresh.dart';
import 'refusing_prefs.dart';
import 'unopenable_prefs.dart';
import 'view_size.dart';

/// A screen that raises the notice from its first frame, the way `AppShell`
/// does.
///
/// A host of its own rather than pumping `AppShell`: that widget builds the
/// whole app - archive controller, push service, home-widget channels - and
/// none of it is what this is about. What is reproduced is the one thing that
/// matters, a post-frame callback with a context inside a Navigator.
/// `shell_rebuild_test.dart` holds the shell to the same window.
class _NoticeHost extends StatefulWidget {
  const _NoticeHost(this.settings);

  final DiagnosticsSettings settings;

  @override
  State<_NoticeHost> createState() => _NoticeHostState();
}

class _NoticeHostState extends State<_NoticeHost> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      showDiagnosticsNoticeIfDue(context, widget.settings);
    });
  }

  @override
  Widget build(BuildContext context) => const Scaffold(body: SizedBox());
}

void main() {
  final l10n = l10nGlobal;

  Finder question() => find.text(l10n.diagnosticsConsentTitle).hitTestable();
  Finder allow() => find.text(l10n.diagnosticsConsentAllow).hitTestable();
  Finder refuse() => find.text(l10n.diagnosticsConsentRefuse).hitTestable();
  Finder continues() => find.text(l10n.commonContinue).hitTestable();
  bool recording(WidgetTester tester) =>
      tester.widget<Switch>(find.byType(Switch)).value;

  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  /// Pumps the host and lets the window finish opening.
  ///
  /// With animations off, or the ladybird would walk for as long as
  /// `pumpAndSettle` was prepared to wait. `ladybird_scene_test.dart` has it
  /// walking.
  Future<DiagnosticsSettings> pumpNotice(
    WidgetTester tester, {
    Locale? locale,
    double textScale = 1,
    bool animated = false,
  }) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        FakeAccessibilityFeatures(disableAnimations: !animated);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final settings = DiagnosticsSettings();
    await pumpFresh(
      tester,
      home: _NoticeHost(settings),
      locale: locale,
      textScale: textScale,
    );
    if (!animated) {
      await tester.pumpAndSettle();
      return settings;
    }
    // One frame for the read, one for the window, and the time it opens in.
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    return settings;
  }

  /// The window itself, whose size is the one that must not jump.
  Size sheet(WidgetTester tester) => tester.getSize(
    find
        .ancestor(
          of: find.byType(LadybirdScene),
          matching: find.byType(Material),
        )
        .first,
  );

  group('while the question is open', () {
    testWidgets('nothing is shared, and nothing is stored', (tester) async {
      final settings = await pumpNotice(tester);

      expect(question(), findsOneWidget);
      expect(settings.consent, isNull);
      expect(settings.shareLogs, isFalse);
      expect(settings.shareReplay, isFalse);
      expect(await onDisk(), isEmpty);
    });

    testWidgets('it says what is sent, what never is, and where to change it', (
      tester,
    ) async {
      await pumpNotice(tester);

      for (final text in [
        l10n.diagnosticsConsentBody,
        l10n.diagnosticsConsentGet,
        l10n.diagnosticsConsentNever,
        l10n.diagnosticsConsentRecording,
        l10n.diagnosticsConsentChange,
      ]) {
        expect(find.text(text), findsOneWidget, reason: text);
      }
    });

    testWidgets('the two answers are the same size', (tester) async {
      // Refusing must not be the smaller target, and it is one careless
      // `Expanded` away.
      await pumpNotice(tester);
      Size sizeOf(String label) => tester.getSize(
        find.ancestor(
          of: find.text(label),
          matching: find.byType(OutlinedButton),
        ),
      );
      expect(
        sizeOf(l10n.diagnosticsConsentRefuse),
        sizeOf(l10n.diagnosticsConsentAllow),
      );
    });

    testWidgets('a tap outside does not close it', (tester) async {
      sizeView(tester, const Size(1200, 900));
      final settings = await pumpNotice(tester);

      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      expect(question(), findsOneWidget);
      expect(settings.consent, isNull);
    });

    testWidgets('nor does the system Back', (tester) async {
      final settings = await pumpNotice(tester);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(question(), findsOneWidget);
      expect(settings.consent, isNull);
    });

    testWidgets('nor a swipe down, nor Escape', (tester) async {
      sizeView(tester, const Size(400, 900));
      final settings = await pumpNotice(tester);

      await tester.fling(question(), const Offset(0, 600), 3000);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(question(), findsOneWidget);
      expect(settings.consent, isNull);
    });

    testWidgets('the policy opens from it, and is not an answer', (
      tester,
    ) async {
      final opened = recordOpenedUrls();
      sizeView(tester, const Size(400, 900));
      final settings = await pumpNotice(tester);

      await tester.tap(find.text(l10n.commonPrivacyPolicy));
      await tester.pumpAndSettle();

      expect(opened, [kPrivacyPolicyUrl]);
      expect(question(), findsOneWidget);
      expect(settings.consent, isNull);
    });
  });

  group('Allow', () {
    testWidgets('stores both halves and says so before it closes', (
      tester,
    ) async {
      final settings = await pumpNotice(tester);
      expect(recording(tester), isTrue);
      await tester.tap(allow());
      await tester.pumpAndSettle();

      // Before **Continue**: leaving the app here has still answered it.
      expect(settings.shareLogs, isTrue);
      expect(settings.shareReplay, isTrue);
      expect(await onDisk(), answeredYes);
      expect(question(), findsNothing);
      expect(allow(), findsNothing);
      expect(refuse(), findsNothing);
      expect(
        find.text(l10n.diagnosticsConsentOnWithRecording).hitTestable(),
        findsOneWidget,
      );

      await tester.tap(continues());
      await tester.pumpAndSettle();
      expect(find.byType(OutlinedButton), findsNothing);
    });

    testWidgets('without the recording, once its switch is off', (
      tester,
    ) async {
      final settings = await pumpNotice(tester);
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(recording(tester), isFalse);
      expect(settings.consent, isNull, reason: 'a switch is not an answer');
      expect(await onDisk(), isEmpty);
      await tester.tap(allow());
      await tester.pumpAndSettle();

      expect(settings.shareLogs, isTrue);
      expect(settings.shareReplay, isFalse);
      expect((await onDisk())['diagnostics.record_screen'], isFalse);
      expect(find.text(l10n.diagnosticsConsentOnWithoutRecording), findsOne);
    });

    testWidgets('the row moves the switch, and so does the switch', (
      tester,
    ) async {
      await pumpNotice(tester);
      expect(recording(tester), isTrue);

      await tester.tap(find.text(l10n.diagnosticsConsentRecordingTitle));
      await tester.pumpAndSettle();
      expect(recording(tester), isFalse);

      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(recording(tester), isTrue);
    });
  });

  testWidgets("Don't allow stores a no to both, and shares nothing", (
    tester,
  ) async {
    final settings = await pumpNotice(tester);
    expect(recording(tester), isTrue, reason: 'and the switch is left on');

    await tester.tap(refuse());
    await tester.pumpAndSettle();

    expect(settings.consent, isFalse);
    expect(settings.shareReplay, isFalse);
    expect(await onDisk(), {
      'diagnostics.consent': false,
      'diagnostics.record_screen': false,
    });
    expect(find.text(l10n.diagnosticsConsentOff).hitTestable(), findsOne);
  });

  testWidgets('Back closes it once there is an answer', (tester) async {
    await pumpNotice(tester);
    await tester.tap(refuse());
    await tester.pumpAndSettle();

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.byType(OutlinedButton), findsNothing);
  });

  testWidgets('two fingers on the two buttons are one answer', (tester) async {
    final settings = await pumpNotice(tester);
    final first = await tester.startGesture(tester.getCenter(refuse()));
    final second = await tester.startGesture(tester.getCenter(allow()));
    // Neither lift is followed by a frame, so both buttons are still there.
    await first.up();
    await second.up();
    await tester.pumpAndSettle();

    expect(settings.consent, isFalse);
    expect((await onDisk())['diagnostics.consent'], isFalse);
  });

  testWidgets('a finger still on the recording when the answer is given does '
      'not change what it said', (tester) async {
    final settings = await pumpNotice(tester);
    final row = find.text(l10n.diagnosticsConsentRecordingTitle);
    final resting = await tester.startGesture(tester.getCenter(row));
    await tester.tap(allow());
    // Before the next frame, which takes the row away.
    await resting.up();
    await tester.pumpAndSettle();

    expect(settings.shareReplay, isTrue);
    expect(find.text(l10n.diagnosticsConsentOnWithRecording), findsOne);
  });

  group('who is asked', () {
    testWidgets('not somebody who has answered, either way', (tester) async {
      for (final answered in [answeredYes, answeredNo]) {
        SharedPreferences.setMockInitialValues(answered);
        await pumpNotice(tester);
        expect(question(), findsNothing, reason: '$answered');
      }
    });

    testWidgets('everybody who only saw the notice before it', (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'diagnostics.notice_shown': true,
        'diagnostics.share_logs': false,
      });
      await pumpNotice(tester);
      expect(question(), findsOneWidget);
    });

    testWidgets('with the recording off, whoever had turned it off before', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'diagnostics.share_replay': false,
      });
      final settings = await pumpNotice(tester);
      expect(recording(tester), isFalse);

      await tester.tap(allow());
      await tester.pumpAndSettle();
      expect(settings.shareLogs, isTrue);
      expect(settings.shareReplay, isFalse);
      expect((await onDisk())['diagnostics.record_screen'], isFalse);
      expect(find.text(l10n.diagnosticsConsentOnWithoutRecording), findsOne);
    });

    testWidgets('again, when it went away without an answer', (tester) async {
      final settings = await pumpNotice(tester);

      Navigator.of(tester.element(question())).pop();
      await tester.pumpAndSettle();

      expect(question(), findsNothing);
      expect(settings.consent, isNull);
      expect(await onDisk(), isEmpty);
    });

    testWidgets('when the store will not open, and the answer holds', (
      tester,
    ) async {
      useUnopenablePrefs();
      final settings = await pumpNotice(tester);
      expect(settings.loaded, isFalse, reason: 'the read really did fail');
      expect(question(), findsOneWidget);
      expect(recording(tester), isFalse, reason: 'a no may be in there');

      await tester.tap(allow());
      await tester.pump();
      await tester.pump();
      expect(settings.shareLogs, isTrue, reason: 'for this run');
      // It says this may be **on** again, which is what they asked for.
      expect(find.text(l10n.diagnosticsOffNotStored), findsNothing);
      await tester.pumpAndSettle();
    });
  });

  group("a Don't allow that could not be stored", () {
    final warning = find.text(l10n.diagnosticsOffNotStored);

    testWidgets('is said, where an older yes may still be in there', (
      tester,
    ) async {
      useUnopenablePrefs();
      final settings = await pumpNotice(tester);
      await tester.tap(refuse());
      await tester.pump();
      await tester.pump();

      expect(settings.consent, isFalse);
      expect(warning, findsOneWidget);
      // Long enough to be read, beside the thanks that came up with it.
      await tester.pump(const Duration(seconds: 5));
      expect(warning, findsOneWidget);
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
    });

    testWidgets('is not, where the store opened after all', (tester) async {
      useUnopenablePrefs();
      final settings = await pumpNotice(tester);
      expect(settings.loaded, isFalse);
      SharedPreferences.setMockInitialValues(const {});
      SharedPreferences.resetStatic();

      await tester.tap(refuse());
      await tester.pump();
      await tester.pump();

      expect((await onDisk())['diagnostics.consent'], isFalse);
      expect(warning, findsNothing);
      await tester.pumpAndSettle();
    });

    testWidgets('is not, where there is only the question to come back', (
      tester,
    ) async {
      useRefusingPrefs();
      final settings = await pumpNotice(tester);
      await tester.tap(refuse());
      await tester.pumpAndSettle();

      expect(settings.answerLost, isTrue);
      expect(warning, findsNothing);
    });
  });

  group('on a desktop', () {
    final desktop = TargetPlatformVariant.desktop();

    testWidgets('nothing offers a recording, and none is stored', (
      tester,
    ) async {
      sizeView(tester, const Size(700, 480));
      final settings = await pumpNotice(tester);
      expect(find.byType(Switch), findsNothing);
      expect(find.text(l10n.diagnosticsConsentRecordingTitle), findsNothing);
      // Nothing to make room for, so nothing is made smaller.
      expect(tester.getSize(find.byType(LadybirdScene)).width, 256);
      sizeView(tester, const Size(1200, 800));
      await tester.pumpAndSettle();
      final window = sheet(tester);

      await tester.tap(allow());
      await tester.pumpAndSettle();

      expect(settings.shareReplay, isFalse);
      expect(await onDisk(), {'diagnostics.consent': true});
      expect(find.text(l10n.diagnosticsConsentOn).hitTestable(), findsOne);
      expect(sheet(tester), window);
    }, variant: desktop);
  });

  group('the picture is told the answer, and comes to rest', () {
    for (final (name, size) in const [
      ('on a phone', Size(400, 900)),
      ('on a desktop', Size(1200, 800)),
    ]) {
      for (final allowed in const [true, false]) {
        testWidgets('$name, ${allowed ? 'Allow' : "Don't allow"}', (
          tester,
        ) async {
          sizeView(tester, size);
          await pumpNotice(tester, animated: true);
          expect(question(), findsOneWidget);
          expect(tester.hasRunningAnimations, isTrue);

          await tester.tap(allowed ? allow() : refuse());
          await tester.pump();
          expect(
            tester.widget<LadybirdScene>(find.byType(LadybirdScene)).answer,
            allowed,
          );
          await tester.pump();
          await tester.pump(const Duration(seconds: 3));
          expect(tester.hasRunningAnimations, isFalse);
        });
      }
    }
  });

  testWidgets('turning the phone does not play the answer again', (
    tester,
  ) async {
    sizeView(tester, const Size(400, 900));
    await pumpNotice(tester, animated: true);
    await tester.tap(allow());
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(tester.hasRunningAnimations, isFalse);

    sizeView(tester, const Size(900, 400));
    await tester.pump();
    await tester.pump();
    expect(find.byType(LadybirdScene), findsOneWidget);
    expect(tester.hasRunningAnimations, isFalse);
  });

  group('it fits', () {
    /// The first line of [text] is on the screen, whatever is under it.
    void starts(WidgetTester tester, String text) {
      final found = find.text(text);
      final style = tester.widget<Text>(found).style!;
      final line = MediaQuery.textScalerOf(tester.element(found))
          .scale(style.fontSize!);
      final scroll = find.ancestor(
        of: found,
        matching: find.byType(SingleChildScrollView),
      );
      expect(
        tester.getRect(scroll).bottom - tester.getRect(found).top,
        greaterThanOrEqualTo(line),
        reason: 'the first line of "$text"',
      );
    }

    /// Both answers can be tapped, with the recording's switch on the screen
    /// above them before anything is scrolled.
    void offered(WidgetTester tester, L10n l10n) {
      expect(tester.takeException(), isNull);
      expect(find.text(l10n.diagnosticsConsentAllow).hitTestable(), findsOne);
      expect(find.text(l10n.diagnosticsConsentRefuse).hitTestable(), findsOne);
      expect(find.byType(Switch).hitTestable(), findsOne);
      starts(tester, l10n.diagnosticsConsentRecordingTitle);
    }

    /// That, and the question as well.
    void asked(WidgetTester tester, L10n l10n) {
      offered(tester, l10n);
      starts(tester, l10n.diagnosticsConsentTitle);
    }

    /// The first line of [text] can be scrolled to, and the last one.
    Future<void> reaches(WidgetTester tester, String text) async {
      final found = find.text(text);
      final scroll = find.ancestor(
        of: found,
        matching: find.byType(SingleChildScrollView),
      );
      for (final (end, alignment) in [('first', 0.0), ('last', 1.0)]) {
        await Scrollable.ensureVisible(
          tester.element(found),
          alignment: alignment,
        );
        await tester.pumpAndSettle();
        final line = tester.getRect(found);
        final seen = tester.getRect(scroll).inflate(0.5);
        final at = alignment == 0 ? line.topCenter : line.bottomCenter;
        expect(seen.contains(at), isTrue, reason: 'the $end line of "$text"');
      }
    }

    /// That, and every line can be scrolled to.
    Future<void> check(WidgetTester tester, L10n l10n) async {
      asked(tester, l10n);
      await reaches(tester, l10n.diagnosticsConsentRecording);
      await reaches(tester, l10n.diagnosticsConsentNever);
      final window = sheet(tester);

      // Answered scrolled down: what replaces the question is at the top.
      await tester.tap(find.text(l10n.diagnosticsConsentAllow));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(sheet(tester), window);
      expect(find.text(l10n.commonContinue).hitTestable(), findsOne);
      expect(
        find.text(l10n.diagnosticsConsentThanksTitle).hitTestable(),
        findsOne,
      );
    }

    for (final (name, size) in const [
      ('a phone', Size(360, 780)),
      // 360x640 and the same one on its side, without the system's bars.
      ('a small phone', Size(360, 592)),
      ('a small phone on its side', Size(640, 312)),
      ('the smallest phone', Size(320, 480)),
      ('a phone on its side', Size(780, 360)),
      ('a desktop window', Size(1200, 800)),
    ]) {
      testWidgets('on $name', (tester) async {
        sizeView(tester, size);
        await pumpNotice(tester);
        await check(tester, l10n);
      });
    }

    testWidgets('and shows a scroll bar where there is more to read', (
      tester,
    ) async {
      // A phone on its side can cut right under the question: it reads as the
      // whole window, and what is sent is not in it.
      sizeView(tester, const Size(780, 360));
      await pumpNotice(tester);
      // The recording's text has one of its own, and a desktop adds none.
      expect(
        find.byType(Scrollbar),
        findsNWidgets(DiagnosticsSettings.replaySupported ? 2 : 1),
      );
      final bar = tester.widget<Scrollbar>(find.byType(Scrollbar).first);
      expect(bar.thumbVisibility, isTrue);
      expect(bar.controller!.position.maxScrollExtent, greaterThan(0));
    }, variant: TargetPlatformVariant.all());

    testWidgets('with the text at twice its size', (tester) async {
      sizeView(tester, const Size(360, 780));
      await pumpNotice(tester, textScale: 2);
      await check(tester, l10n);
    });

    testWidgets('on its side with the largest text there is', (tester) async {
      // The buttons do not scroll, and took the whole of it: Allow could be
      // tapped with nothing above it to say what was being allowed.
      sizeView(tester, const Size(667, 375));
      await pumpNotice(tester, textScale: 3.12);
      expect(tester.takeException(), isNull);
      expect(allow(), findsOneWidget);
      // One line of the longest text on it, and the rest by scrolling.
      expect(
        tester.getSize(find.byType(SingleChildScrollView).first).height,
        greaterThan(14 * 1.45 * 3.12),
      );
      offered(tester, l10n);
    });

    testWidgets('in half a phone, without the picture', (tester) async {
      sizeView(tester, const Size(360, 330));
      await pumpNotice(tester);
      asked(tester, l10n);
      expect(find.byType(LadybirdScene), findsNothing);
    });

    testWidgets('in half a phone with large text, where the recording scrolls '
        'beside its switch', (tester) async {
      sizeView(tester, const Size(360, 420));
      await pumpNotice(tester, textScale: 2);
      asked(tester, l10n);

      final title = find.text(l10n.diagnosticsConsentRecordingTitle);
      final before = tester.getTopLeft(title);
      await tester.dragFrom(
        tester.getCenter(find.byType(SingleChildScrollView).last),
        const Offset(0, -60),
      );
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(title).dy, lessThan(before.dy));
      expect(recording(tester), isTrue, reason: 'a drag is not a tap');
      expect(find.byType(Switch).hitTestable(), findsOne);
    });

    testWidgets('with the picture at half its size only where it is short', (
      tester,
    ) async {
      double picture() => tester.getSize(find.byType(LadybirdScene)).width;
      for (final (size, width) in const [
        (Size(360, 752), 256.0),
        (Size(360, 592), 128.0),
        (Size(780, 360), 128.0),
        (Size(1200, 800), 256.0),
      ]) {
        sizeView(tester, size);
        SharedPreferences.resetStatic();
        await pumpNotice(tester);
        expect(picture(), width, reason: '$size');
      }

      // The system's bars are not room, for any part of the window.
      sizeView(tester, const Size(360, 740));
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 48);
      SharedPreferences.resetStatic();
      await pumpNotice(tester);
      expect(picture(), 128);
    });

    testWidgets('with the recording whole wherever there is room for it', (
      tester,
    ) async {
      sizeView(tester, const Size(360, 592));
      await pumpNotice(tester);
      final row = tester.widget<Scrollbar>(find.byType(Scrollbar).last);
      expect(row.controller!.position.maxScrollExtent, 0);
    });

    testWidgets('with one line under the buttons only where it is short', (
      tester,
    ) async {
      // Small text, or the test font would not fit both on one line anywhere.
      for (final (size, shared) in const [
        (Size(780, 360), true),
        (Size(1200, 800), false),
      ]) {
        sizeView(tester, size);
        SharedPreferences.resetStatic();
        await pumpNotice(tester, textScale: 0.8);
        final change = tester.getRect(find.text(l10n.diagnosticsConsentChange));
        final policy = tester.getRect(find.text(l10n.commonPrivacyPolicy));
        expect(policy.top < change.bottom, shared, reason: '$size');
      }
    });

    testWidgets('in every language', (tester) async {
      sizeView(tester, const Size(360, 640));
      for (final locale in L10n.supportedLocales) {
        SharedPreferences.setMockInitialValues(<String, Object>{});
        SharedPreferences.resetStatic();
        await pumpNotice(tester, locale: locale);
        await check(tester, lookupL10n(locale));
      }
    });
  });

  testWidgets('a screen reader is told what the answer did', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpNotice(tester);
    await tester.tap(refuse());
    await tester.pumpAndSettle();

    expect(
      tester.getSemantics(find.text(l10n.diagnosticsConsentOff)),
      isSemantics(isLiveRegion: true),
    );
    // Hidden and still laid out, so it has to be out of the reader's way too.
    expect(find.semantics.byLabel(l10n.diagnosticsConsentTitle), findsNothing);
    handle.dispose();
  });

  testWidgets('a screen reader is given the recording as one switch', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    for (final scale in [1.0, 2.0]) {
      sizeView(tester, const Size(360, 420));
      SharedPreferences.resetStatic();
      await pumpNotice(tester, textScale: scale);
      expect(
        tester.getSemantics(find.byType(Switch)),
        isSemantics(
          label:
              '${l10n.diagnosticsConsentRecordingTitle}\n'
              '${l10n.diagnosticsConsentRecording}',
          hasToggledState: true,
          isToggled: true,
          hasTapAction: true,
        ),
        reason: 'text x$scale',
      );
    }
    handle.dispose();
  });

  // What is answered here has to be what `Telemetry` listens to. With a second
  // object Allow would start nothing and off would stop nothing, and no widget
  // test can see it: pumping `main()` is not on offer. The way
  // `rail_settings_test.dart` checks the same function.
  test('main() hands the app the settings Telemetry listens to', () {
    final whole = File('lib/main.dart').readAsStringSync();
    final start = whole.indexOf('Future<void> _runApp(');
    expect(start, isNonNegative, reason: '_runApp has moved');
    expect(
      whole.substring(start),
      contains('diagnostics: core.telemetry.settings,'),
    );
  });
}
