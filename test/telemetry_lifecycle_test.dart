// `Telemetry.start`, `stop` and the switch that drives them — ADR 0013 §1.
//
// None of this could run before. `QU_SENTRY_DSN` is a `String.fromEnvironment`
// and no `--dart-define` reaches `flutter test`, so `TelemetryPlan.why`
// named a reason in every run and `start()` returned at its own guard. Three
// blocking bugs shipped in that blind spot and a review found all three:
//
//  * the `_reconcile` listener went on inside `start()`'s success block and
//    came off in `stop()`, which made the switch one-way, once, per process -
//    turning it off removed it, so turning it back on did nothing;
//  * a `start()` that threw after `Sentry.init` left a live hub with
//    `_running == false`, so `stop()` refused to run and reporting could not
//    be turned off at all;
//  * a `stop()` whose close failed set `_running = false` anyway, so the
//    switch said off while the native handler was still up.
//
// The DSN, the init and the shutdown are injected for exactly this.
import 'dart:async';

import 'package:flipperlib/flipperlib.dart'
    show
        FlipperLogLevel,
        FlipperUsbFault,
        FlipperUsbFaultKind,
        FlipperUsbOperation,
        Log,
        flipperUsbFaultSink;
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/widgets.dart' show Builder, Size, SizedBox, Widget;
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:qunleashed/services/build_identity.dart';
import 'package:qunleashed/services/connection/connect_report.dart';
import 'package:qunleashed/services/guarded.dart';
import 'package:qunleashed/services/http/app_http.dart';
import 'package:qunleashed/services/logging.dart';
import 'package:qunleashed/services/telemetry/scrub.dart';
import 'package:qunleashed/services/telemetry/settings.dart';
import 'package:qunleashed/services/telemetry/telemetry.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'diagnostics_prefs.dart';
import 'kept_lines.dart';
import 'native_install_id.dart';
import 'quiet_log.dart';
import 'refusing_prefs.dart';
import 'unopenable_prefs.dart';
import 'sentry_capture.dart';
import 'telemetry_sinks.dart';

/// Which seam each case reads, and why they are not all the same one.
///
/// This file is the one that owns `LogService.keptSink`, so the recorder in
/// `kept_lines.dart` fights it in two ways:
///
///  * [installedSinks] asserts on whether the hook is set *at all*, and a
///    recorder sitting in it would make "nothing was installed" unobservable -
///    which is exactly what the no-DSN and switch-off cases must show. Hence
///    [keptRecorder]: the predicates below discount it, so the recorder can
///    stay installed and still be told apart from a sink `Telemetry` wired.
///  * `start()` put `Telemetry`'s own sink in `keptSink` over the recorder, and
///    a close that fails returns before `_wireSinks(on: false)` - so when a
///    failed close is logged the recorder is not listening either way. That one
///    case reads the console, and [onConsole] is there so it does not silently
///    become vacuous if this file is ever added to CI's quiet job.
///
/// Everything else reads the recorder, deliberately: `caught` and `error` are
/// kept in a build that prints nothing, which is the whole of §5, and an
/// assertion that went through the console instead would be build-dependent
/// for no reason.
int get onConsole => LogService.printing ? 1 : 0;

/// A stand-in for the SDK's own lifecycle.
class _FakeSdk {
  int inits = 0;
  int closes = 0;

  /// Thrown by [init] when set, to drive the half-initialised state.
  Object? initThrows;

  /// Thrown by [close] when set.
  Object? closeThrows;

  /// How many closes [closeThrows] applies to, after which [close] succeeds.
  ///
  /// A safety valve, and the reason it exists is worth stating: a missing
  /// termination guard on the replay restart does not spin, it starves the
  /// event queue, so no timer fires and a test's own `Timeout` cannot fire
  /// either - the run wedges for good and takes CI with it. Letting the close
  /// succeed eventually breaks any loop, so the regression arrives as a
  /// failed count instead of a hang.
  int closeThrowsLimit = 1 << 30;

  /// The replay error rate each [init] was given, in order.
  ///
  /// A count of inits cannot tell a restart carrying a new rate from a second
  /// init carrying the old one, and that difference is the whole of the replay
  /// switch.
  final rates = <double?>[];

  /// The options the configure callback produced, so the block is checkable.
  SentryFlutterOptions? options;

  Future<void> init(void Function(SentryFlutterOptions) configure) async {
    inits += 1;
    final built = SentryFlutterOptions();
    configure(built);
    options = built;
    rates.add(built.replay.onErrorSampleRate);
    final boom = initThrows;
    if (boom != null) throw boom;
  }

  Future<void> close() async {
    closes += 1;
    final boom = closeThrows;
    if (boom != null && closes <= closeThrowsLimit) throw boom;
  }
}

/// Whether `Telemetry` has a kept-log sink in place.
///
/// Discounts the test's own recorder, which `recordKeptLines` leaves in the
/// same static. Without it the recorder would count as a sink, so every
/// "nothing was installed" assertion below could never see an empty set and
/// would fail on arrangement rather than on a defect - and [allSinksInstalled]
/// is the one that would go the other way, passing on the recorder alone.
///
/// **The discount is also a blind spot, and it is this slot alone.** A leaked
/// `_wireSinks(on: true)` that lands *between* cases puts a stale instance's
/// `_reportKept` here, and the next `setUp`'s `recordKeptLines` overwrites it
/// with the recorder before any assertion runs - so a recurrence whose only
/// leaked hook is this one reads as clean. The other five have no such cover.
/// Found by review, by reproducing the leak: it showed four sinks of the five
/// there were then.
bool get telemetryKeptSinkInstalled =>
    LogService.keptSink != null && LogService.keptSink != keptRecorder;

/// Which of the six hooks are installed, by name.
///
/// Named rather than counted, because the one time this file has failed on CI
/// the message was `Expected: false / Actual: <true>` and the investigation had
/// nothing to go on - #423 could not even say which sink had been wired, let
/// alone by whom. Every "nothing is installed" assertion below reads this, so
/// the next occurrence names the hook and narrows the search to the one method
/// that writes it.
Set<String> get installedSinks => <String>{
  if (guardedFailureSink != null) 'guardedFailureSink',
  if (telemetryKeptSinkInstalled) 'LogService.keptSink',
  if (LogService.breadcrumbSink != null) 'LogService.breadcrumbSink',
  if (AppHttp.exchangeSink != null) 'AppHttp.exchangeSink',
  if (connectFailureSink != null) 'connectFailureSink',
  if (flipperUsbFaultSink != null) 'flipperUsbFaultSink',
};

/// The masking rules the options block added, §6.4's gate, as
/// `'<type>: <decision>'`.
///
/// Public API throughout: `privacy` and `privacy.toJson()` are both
/// unannotated, and `toJson` emits `'${rule.name}: ${rule.description}'`.
/// `options.dart` passes no `description` to these, so the SDK fills it with
/// the literal `'mask'` or `'unmask'` and the decision lands in the string.
/// They therefore read `SensitiveSurface: mask`. The rule for a `RawImage` is a
/// callback and has a description of ours, which says only that it is there.
///
/// **That is the whole point of reading it this way.** The earlier version of
/// this helper mapped `userMaskingRules` to `rule.name` behind an
/// `invalid_use_of_internal_member` ignore, and `mask<T>()` and `unmask<T>()`
/// both append a rule named `T.toString()` - so `mask` -> `unmask` passed
/// every case in this file, including the one named for these masks. It was
/// not a hypothetical: a reviewer made that edit and the suite went green.
/// `unmask` is the worst possible failure here, because it applies to the
/// subtree and short-circuits later rules, so it also defeats `maskAllText`
/// inside the hex table.
///
/// What the SDK makes of these rules is `replay_masks_test.dart`'s, over the
/// widgets themselves.
/// Every rule §6.4's block installs, as `privacy.toJson()` renders them.
///
/// Named for the whole list and not for the masks: since §6.4 gained two
/// `unmask` rules this returns both kinds, and `maskedTypes` would have read
/// as a filter it never was.
///
/// One list because there were two, and both were incomplete: they asserted
/// three of the seven rules that existed, so the four added last - including
/// the net and the default text editor - were pinned by nothing, while
/// `options.dart` said the rules "are checked in
/// `test/telemetry_lifecycle_test.dart` rather than trusted".
const kMaskedSurfaces = [
  'SensitiveSurface: mask',
  'FlutterMap: mask',
  'CodeEditor: mask',
  'TerminalView: mask',
  'RawMagnifier: mask',
  'RawImage: mask unless in an Image',
];

/// The rules §6.4 installs in the other direction.
///
/// Pinned with the same care and for a sharper reason: these are the only
/// ones in the app that show anything, and an `unmask` turned into a `mask`
/// would put the grey boxes back over every button and tab - the state that
/// made replay unusable in the first place. The last is a callback, so what it
/// decides is `replay_masks_test.dart`'s.
const kUnmaskedSurfaces = [
  'VisibleSurface: unmask',
  'Icon: unmask',
  'Text: mask unless it is the app\'s own',
];

Iterable<String> maskingRules(SentryFlutterOptions options) =>
    (options.privacy.toJson()['maskingRules'] as List<dynamic>? ??
            const <dynamic>[])
        .cast<String>();

/// Whether all six are.
///
/// Derived from [installedSinks] rather than restating the list: `_wireSinks`
/// is one list in production precisely so that adding a sink means editing one
/// place, and `telemetry_sinks.dart` is the other half of that argument. This
/// file should not become the third.
bool get allSinksInstalled => installedSinks.length == 6;

void main() {
  setUp(recordKeptLines);

  late _FakeSdk sdk;
  late DiagnosticsSettings settings;

  setUp(() {
    SharedPreferences.setMockInitialValues(answeredYes);
    sdk = _FakeSdk();
    settings = DiagnosticsSettings();
  });

  tearDown(resetTelemetrySinks);

  /// A `Telemetry` that cannot outlive the case that built it.
  ///
  /// `_reconcile` ends in `_guard(..., start/stop)`, which is fire-and-forget
  /// by design - nothing waits on reporting - so an instance can still have a
  /// transition in flight when its case returns, and `_wireSinks` is the only
  /// thing in `lib/` that writes any of the six sinks. A case that finished
  /// could therefore install hooks into the next one's `expect`, which is the
  /// shape #423 names.
  ///
  /// `closeForExit` and not `stop`, for two reasons. `stop()` returns at its
  /// own guard while `_settling`, which is exactly the state an in-flight
  /// transition is in, so it is not a shutdown at all in the case that
  /// matters. Worse: its `finally` reconciles against a switch that is still
  /// on, so it starts the SDK again - substituting it here reproduces #423
  /// deterministically, and the group below records that at length.
  ///
  /// `closeForExit` instead sets the one-way `_closedForExit` latch, which
  /// `start` reads in its entry guard and `_reconcile` reads on entry, so the
  /// instance can begin nothing further.
  ///
  /// `test/firmware_fixture.dart`'s `mountedDevice` does the same for
  /// `DeviceController`, and for the same reason: an object holding a
  /// subscription and a timer is shut down inside the case that built it.
  ///
  /// **The latch alone is not enough, which is what the pump is for.** `start`
  /// reads `_closedForExit` once, in that entry guard, and never again across
  /// `settings.load()`, `BuildIdentity.resolve()` or `_init`; for a transition
  /// parked in any of those `_running` is still false, so `closeForExit`
  /// returns early and it finishes anyway. The last case in `closed for exit`
  /// pins that.
  ///
  /// One side effect worth knowing: on the failing-close path `_tearDown`
  /// returns before `_wireSinks(on: false)`, so the kept sink is still
  /// `Telemetry`'s when it logs the failure - and this teardown therefore
  /// drives one more fire-and-forget report after the case's assertions. It is
  /// harmless (`_guard` catches, the hub is down) but it is real.
  Telemetry build({
    String dsn = 'https://key@o1.ingest.de.sentry.io/2',
    Future<void> Function(void Function(SentryFlutterOptions))? init,
    Future<void> Function()? shutdown,
    Future<String?> Function()? nativeDatabasePath,
  }) {
    final telemetry = Telemetry(
      settings: settings,
      dsn: dsn,
      init: init ?? sdk.init,
      shutdown: shutdown ?? sdk.close,
      nativeDatabasePath: nativeDatabasePath,
    );
    addTearDown(() async {
      await quietlyAsync(telemetry.closeForExit);
      // The latch stops a *new* transition; this is what deals with one
      // already in flight. A continuation that lands here lands inside the
      // teardown, where the declared `tearDown(resetTelemetrySinks)` - which
      // runs after this, by `addTearDown`'s documented ordering - still clears
      // up after it. Without the pump it could land in the next case instead,
      // which is #423.
      await pumpEventQueue();
    });
    return telemetry;
  }

  group('coming up', () {
    test('installs all six hooks and raises the library pin', () async {
      // The pin is derived from whether `breadcrumbSink` is set, and
      // `attachFlipperlibSink()` has to run after the assignment. Swap the two
      // and §4's whole breadcrumb timeline is silently empty - nothing else
      // would fail.
      final telemetry = build();
      await telemetry.start();

      expect(telemetry.running, isTrue);
      expect(allSinksInstalled, isTrue);
      if (!LogService.printing) {
        expect(Log.level, FlipperLogLevel.info);
      }
    });

    test('is idempotent', () async {
      final telemetry = build();
      await telemetry.start();
      await telemetry.start();
      expect(sdk.inits, 1);
    });

    test('a build with no DSN installs nothing and says why once', () async {
      final telemetry = build(dsn: '');
      await quietlyAsync(telemetry.start);

      expect(sdk.inits, 0);
      expect(telemetry.running, isFalse);
      expect(
        installedSinks,
        isEmpty,
        reason: 'a sink was wired where nothing should have wired one',
      );
      expect(keptLines.where((l) => l.contains('no DSN')), hasLength(1));
    });

    test('nothing is brought up before there is an answer', () async {
      // The gate. `_initCore` awaits this on both entry points, so it is also
      // the whole of what the home-screen widget's isolate does about it.
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final telemetry = build();
      await quietlyAsync(telemetry.start);

      expect(sdk.inits, 0);
      expect(telemetry.running, isFalse);
      expect(installedSinks, isEmpty);
      expect(keptLines.where((l) => l.contains('not answered')), hasLength(1));
    });

    test('nor where the store will not open, whatever is in it', () async {
      useUnopenablePrefs();
      final telemetry = build();
      await quietlyAsync(telemetry.start);

      expect(sdk.inits, 0);
      expect(telemetry.running, isFalse);
      expect(installedSinks, isEmpty);
    });

    test(
      'Allow brings it up over such a store, and the report says why it will '
      'be asked again',
      () async {
        recordKeptLines();
        useUnopenablePrefs();
        final telemetry = build();

        final printed = await printedAsync(() async {
          await telemetry.start();
          await settings.answer(allow: true, replay: true);
          await pumpEventQueue();
        });

        expect(telemetry.running, isTrue);
        expect(
          printed.where(
            (l) =>
                l.contains('the answer was not stored') &&
                l.contains('would not open'),
          ),
          hasLength(onConsole),
        );
        expect(keptAbout('going by the answer given in this run'), isNotEmpty);
      },
    );

    test('Allow brings it up, with the recording as it was left', () async {
      for (final replay in [true, false]) {
        SharedPreferences.setMockInitialValues(<String, Object>{});
        sdk = _FakeSdk();
        settings = DiagnosticsSettings();
        final telemetry = build();
        await quietlyAsync(telemetry.start);

        await settings.answer(allow: true, replay: replay);
        await pumpEventQueue();

        expect(telemetry.running, isTrue);
        // One entry: a second would be a restart, which is a recorder that
        // came up for somebody who had switched it off.
        expect(sdk.rates, [replay ? 1.0 : 0.0]);
        expect(sdk.closes, 0);
        await telemetry.closeForExit();
      }
    });

    test('an answer the store refused is reported once something can be sent', () async {
      // The store's own line is written before there is anything to send it, so
      // somebody asked at every launch was somebody nobody heard about.
      recordKeptLines();
      useRefusingPrefs();
      final telemetry = build();

      final printed = await printedAsync(() async {
        await telemetry.start();
        await settings.answer(allow: true, replay: true);
        await pumpEventQueue();
      });

      expect(telemetry.running, isTrue);
      bool isIt(String line) => line.contains('the answer was not stored');
      expect(printed.where(isIt), hasLength(onConsole));
      // And after `Telemetry` had put its own sink in this recorder's place.
      expect(keptLines.where(isIt), isEmpty);
      expect(keptAbout('did not persist'), isNotEmpty);
    });

    test('and so is a yes from Settings', () async {
      recordKeptLines();
      useRefusingPrefs(answeredNo);
      final telemetry = build();

      final printed = await printedAsync(() async {
        await telemetry.start();
        await settings.setShareLogs(true);
        await pumpEventQueue();
      });

      expect(telemetry.running, isTrue);
      expect(
        printed.where((l) => l.contains('the answer was not stored')),
        hasLength(onConsole),
      );
    });

    test("Don't allow brings nothing up", () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final telemetry = build();
      await quietlyAsync(telemetry.start);

      await settings.answer(allow: false, replay: true);
      await pumpEventQueue();

      expect(sdk.inits, 0);
      expect(telemetry.running, isFalse);
    });

    test('the switch being off installs nothing', () async {
      SharedPreferences.setMockInitialValues(answeredNo);
      final telemetry = build();
      await quietlyAsync(telemetry.start);

      expect(sdk.inits, 0);
      expect(
        installedSinks,
        isEmpty,
        reason: 'a sink was wired where nothing should have wired one',
      );
      expect(keptLines.where((l) => l.contains('Settings')), hasLength(1));
    });

    test('§6.1 is set by the block, not left to the SDK default', () async {
      // All three default to false, so the case below passes with any of
      // them deleted. Here they start the other way.
      SentryFlutterOptions? built;
      await build(
        init: (configure) async {
          final options = SentryFlutterOptions()
            ..sendDefaultPii = true
            ..attachScreenshot = true
            ..attachViewHierarchy = true;
          configure(options);
          built = options;
        },
      ).start();

      final options = built;
      expect(options, isNotNull, reason: 'or this proves nothing');
      expect(options!.sendDefaultPii, isFalse);
      expect(options.attachScreenshot, isFalse);
      expect(options.attachViewHierarchy, isFalse);
    });

    test('the send hooks hand back what they scrubbed', () async {
      // Set is not enough: `(log, hint) => null` is set too, and with
      // `enableLogs` gone in 10 a hook that drops is the only way the logs
      // channel stops.
      Scrub.debugUseHomes([r'C:\Users\Myte']);
      addTearDown(() => Scrub.debugUseHomes(null));
      await build().start();
      final options = sdk.options!;
      const raw = r'[CLI] could not open C:\Users\Myte\badge.nfc';
      const scrubbed = r'[CLI] could not open ~\<name>.nfc';

      final log = await options.beforeSendLog!(
        SentryLog(
          timestamp: DateTime.utc(2026),
          traceId: SentryId.newId(),
          level: SentryLogLevel.error,
          body: raw,
          attributes: const <String, SentryAttribute>{},
        ),
        Hint(),
      );
      final event = await options.beforeSend!(
        SentryEvent(message: SentryMessage(raw)),
        Hint(),
      );

      expect(log?.body, scrubbed);
      expect(event?.message?.formatted, scrubbed);
    });

    test('§6 and §8 reach the options', () async {
      // The options block is where the privacy decisions live, and a test is
      // the only thing that notices if one is dropped.
      await build().start();
      final options = sdk.options!;

      expect(options.sendDefaultPii, isFalse);
      expect(options.attachScreenshot, isFalse);
      expect(options.enablePrintBreadcrumbs, isFalse);
      expect(options.tracesSampleRate, 1.0);
      // Not the SDK's own 1000 and 30; `options.dart` says why. #771
      expect(options.maxSpans, 500);
      expect(options.maxCacheItems, 100);
      expect(options.attachViewHierarchy, isFalse);
      // 10's default makes every span the app starts a no-op. `options.dart`.
      expect(options.traceLifecycle, SentryTraceLifecycle.static);
      expect(options.enableFramesTracking, isFalse);
      // Not a preference, and not §6 either. On, the enricher listens to
      // `LicenseRegistry` to build `event.modules`, and Flutter's delegate
      // loads `NOTICES.Z` from an `onListen` whose throw nothing can catch.
      // On a build missing that asset the capture then never finishes, so the
      // event is neither sent nor counted as lost. QUNLEASHED-1J, #388.
      expect(options.reportPackages, isFalse);
      // All three scrubbing hooks, not just the one. A log never passes
      // through `beforeSend`, and a transaction only reaches it when
      // `beforeSendTransaction` is unset.
      expect(options.beforeSend, isNotNull);
      expect(options.beforeSendTransaction, isNotNull);
      expect(options.beforeSendLog, isNotNull);
    });

    test('records a replay for an error and never a session', () async {
      await build().start();
      final replay = sdk.options!.replay;

      expect(replay.onErrorSampleRate, 1.0);
      // Zero, and not pending a decision: continuous recording feeds the same
      // envelope cache that was measured dropping error events under load.
      expect(replay.sessionSampleRate, anyOf(isNull, 0.0));
    });

    test('masks every surface §6.4 names, and masks rather than '
        'unmasks them', () async {
      // The gate itself. Both defaults are on and neither reaches these: the
      // hex editor paints card bytes with a `TextPainter` inside a
      // `CustomPainter`, so it is not a `Text`, and the remote screen is a
      // `RawImage`, so it is not an `Image`. Without the two rules, switching
      // replay on records every card dump and the live device screen.
      await build().start();
      final options = sdk.options!;

      expect(options.privacy.maskAllText, isTrue);
      expect(options.privacy.maskAllImages, isTrue);
      expect(maskingRules(options), containsAll(kMaskedSurfaces));
    });

    test('unmasks the chrome, so a replay is legible', () async {
      // The other half of the gate. The rules above exist because
      // `maskAllText` does *not* reach a `CustomPainter` or a `RenderBox`;
      // these exist because it reaches everything else, which is what made
      // the first replays useless - a rectangle where each button, tab and
      // title had been. These name what may be seen.
      await build().start();

      expect(maskingRules(sdk.options!), containsAll(kUnmaskedSurfaces));
    });

    test('the replay switch off leaves the error rate at zero', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        ...answeredYes,
        'diagnostics.record_screen': false,
      });

      await build().start();

      expect(sdk.options!.replay.onErrorSampleRate, 0.0);
      // And the rest of reporting is untouched: §1's second switch is one
      // signal fewer, not a reason to send nothing.
      expect(sdk.options!.dsn, isNotNull);
      expect(allSinksInstalled, isTrue);
    });

    test('masks every surface even with replay switched off', () async {
      // The rules do not depend on the rate, and should not: the switch can
      // move while the app runs, and a rule added only on the recording path
      // would be the one missing from the build that starts recording.
      SharedPreferences.setMockInitialValues(<String, Object>{
        ...answeredYes,
        'diagnostics.record_screen': false,
      });

      await build().start();

      expect(
        maskingRules(sdk.options!),
        containsAll([...kMaskedSurfaces, ...kUnmaskedSurfaces]),
      );
    });
  });

  group('what a start puts on a report', () {
    // The install's ID (#698) and the version (#753), through a real hub:
    // `start()` brings it up with the seam's `init`, and the report it then
    // sends is read back. Reading only whether an ID was found would pass with
    // the ID put nowhere, or on the hub before `_init` replaced it.
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    late CapturedSignals seen;

    Future<void> realHub(void Function(SentryFlutterOptions) _) async =>
        seen = await captureSignals();

    /// A `nativeDatabasePath` seam that answers sentry-native's database
    /// folder, with its `installation_id` as sentry-native writes it, or
    /// missing when [withId] is false.
    Future<String?> Function() database({bool withId = true}) {
      final path = nativeDatabase(withId ? nativeIdFile : null);
      return () async => path;
    }

    /// A report sent after `start()`, by its message so that anything else the
    /// wired sinks capture does not count.
    Future<SentryEvent> aReport() async {
      await Sentry.captureMessage('[Test] after start');
      return seen.events.singleWhere(
        (e) => e.message?.formatted == '[Test] after start',
      );
    }

    Future<SentryUser?> userOnAReport() async => (await aReport()).user;

    /// Waits for a start made by the switch, whose future nobody holds, to
    /// name the install.
    ///
    /// Against a clock and not `pumpEventQueue()`: the ID is read from a real
    /// file, and no number of event-loop turns covers a disk. `running` is up
    /// before that read, so it cannot be what this waits for. An ID that never
    /// comes is left for the caller's `expect` to report.
    Future<void> untilNamed() async {
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      SentryUser? user;
      while (user == null && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await Sentry.configureScope((scope) => user = scope.user);
      }
    }

    test('the version, as a tag', () async {
      PackageInfo.setMockInitialValues(
        appName: 'qUnleashed',
        packageName: 'qunleashed',
        version: '0.20.1',
        buildNumber: '121240',
        buildSignature: '',
      );
      // Another case may have read the stamp already, without a version.
      BuildIdentity.debugForget();
      addTearDown(BuildIdentity.debugForget);

      await build(init: realHub).start();

      expect((await aReport()).tags, containsPair('version', '0.20.1'));
    });

    // Which platforms need the ID is pinned for every platform by 'only
    // Windows and Linux carry the ID from Dart' in
    // `telemetry_install_id_test.dart`. These two take one platform from each
    // side, to show `start()` asks `installIdNeeded`; the restart case below
    // covers Linux.
    test("Windows reports carry sentry-native's ID", () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final telemetry = build(init: realHub, nativeDatabasePath: database());

      await telemetry.start();

      expect(telemetry.running, isTrue);
      expect((await userOnAReport())?.id, nativeId);
    });

    test('macOS reports get none from here', () async {
      // Its native SDK puts its own on every event, and one set from Dart
      // would replace it.
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final telemetry = build(init: realHub, nativeDatabasePath: database());

      await telemetry.start();

      expect(telemetry.running, isTrue, reason: 'or this proves nothing');
      expect(await userOnAReport(), isNull);
    });

    test('no ID to read leaves reporting up, without a user', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final telemetry = build(
        init: realHub,
        nativeDatabasePath: database(withId: false),
      );

      await telemetry.start();

      // The line it logs is `telemetry_install_id_test.dart`'s to check:
      // `start()` has put its own sink over the recorder by then, as the doc
      // on `onConsole` above describes.
      expect(telemetry.running, isTrue);
      expect(await userOnAReport(), isNull);
    });

    test('the hub a restart brings up is named again', () async {
      // Every start makes a new hub with an empty scope, so the ID has to go
      // on each one, not once per process.
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final telemetry = build(
        init: realHub,
        shutdown: Sentry.close,
        nativeDatabasePath: database(),
      );
      await telemetry.start();

      await settings.setShareLogs(false);
      await pumpEventQueue();
      expect(telemetry.running, isFalse);
      await settings.setShareLogs(true);
      await untilNamed();

      expect(telemetry.running, isTrue);
      expect((await userOnAReport())?.id, nativeId);
    });
  });

  group('an init that fails part way', () {
    test('closes the hub rather than leaving it up and unstoppable', () async {
      // `Sentry.init` enables the hub before running its integrations and
      // `_callIntegrations` has no per-integration catch, so a throw here
      // means a live hub. Leaving `_running` false would make `stop()` refuse
      // and the user could not turn reporting off for the session.
      sdk.initThrows = StateError('native integration refused');
      final telemetry = build();

      await quietlyAsync(telemetry.start);

      expect(telemetry.running, isFalse);
      expect(sdk.closes, 1, reason: 'the live hub was closed');
      expect(
        installedSinks,
        isEmpty,
        reason: 'a sink was wired where nothing should have wired one',
      );
      expect(
        keptLines.where((l) => l.contains('[Telemetry] init failed')),
        hasLength(1),
        reason: 'and `_tearDown` put the recorder back before this was logged',
      );
    });

    test('never throws, because _initCore awaits it unguarded', () async {
      sdk.initThrows = StateError('nope');
      await expectLater(build().start(), completes);
    });
  });

  group('going down', () {
    test('clears all six hooks and lowers the pin', () async {
      final telemetry = build();
      await telemetry.start();

      await telemetry.stop();

      expect(telemetry.running, isFalse);
      expect(
        installedSinks,
        isEmpty,
        reason: 'a sink was wired where nothing should have wired one',
      );
      if (!LogService.printing) {
        expect(Log.level, FlipperLogLevel.warning);
      }
    });

    test(
      'a close that fails keeps running true, so the switch cannot lie',
      () async {
        // The native handler may still be up. Saying otherwise would make the
        // switch claim something that did not happen, and would make
        // `_reconcile` refuse to try again.
        final telemetry = build();
        await telemetry.start();
        sdk.closeThrows = StateError('close refused');

        // The console, and the only case that needs it. `start()` replaced
        // the recorder in `keptSink` with `Telemetry`'s own, and `_tearDown`
        // returns inside its `catch` before `_wireSinks(on: false)` - so on
        // this path the hooks are never taken off and the recorder is gone
        // regardless. `onConsole` rather than 1 so a quiet build reads as "not
        // observable here" instead of silently asserting nothing.
        final lines = await printedAsync(telemetry.stop);

        expect(telemetry.running, isTrue);
        expect(
          lines.where((l) => l.contains('may still be running')),
          hasLength(onConsole),
        );
      },
    );

    test('never throws', () async {
      final telemetry = build();
      await telemetry.start();
      sdk.closeThrows = StateError('nope');
      await expectLater(telemetry.stop(), completes);
    });
  });

  group('wrap', () {
    // The whole of what makes replay capture anything, and it had no test.
    //
    // Everything else in this feature fails loudly when it breaks: a dropped
    // mask fails a case below, a renamed widget fails to compile. This one
    // fails silently in both directions - without the wrapper
    // `ScreenshotRecorder.capture` finds no render object and records nothing
    // for the life of the process, and the SDK's own warning about that is
    // compiled out of release builds by `RuntimeChecker.kDebugMode`. So the
    // switch would say replay is on and nothing would ever be recorded, with
    // no line anywhere.
    testWidgets('puts the recorder above the app when there is a DSN', (
      tester,
    ) async {
      const child = SizedBox.shrink();
      await tester.pumpWidget(build().wrap(child));

      final recorder = tester.widget<SentryScreenshotWidget>(
        find.byType(SentryScreenshotWidget),
      );
      expect(recorder.child, same(child));
      // `SentryWidget` is what every SDK example reaches for, and it also
      // mounts `SentryUserInteractionWidget` - which turns on a breadcrumb
      // carrying ten ancestors' labels past a scrubber that only rewrites
      // top-level strings, and a transaction per tap at `tracesSampleRate`
      // 1.0. `options.dart` pins both flags off; this is the other half of
      // that, and it is a one-word edit away from being undone.
      expect(find.byType(SentryWidget), findsNothing);
    });

    testWidgets('tells the recorder the size of the window after a start that '
        'comes from an answer', (tester) async {
      // What `ReplayIntegration` does inside init: it registers for the next
      // build, because init has just forgotten the last one. With no build
      // there was no size, and on Android no recording, while the window said
      // reports were on with one.
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final sizes = <Size?>[];
      var builds = 0;
      final telemetry = build(
        init: (configure) async {
          await sdk.init(configure);
          // ignore: invalid_use_of_internal_member
          SentryScreenshotWidget.reset();
          // ignore: invalid_use_of_internal_member
          SentryScreenshotWidget.onBuild((status, _) {
            sizes.add(status.size);
            return true;
          });
        },
      );
      // ignore: invalid_use_of_internal_member
      addTearDown(SentryScreenshotWidget.reset);
      await tester.runAsync(telemetry.start);
      await tester.pumpWidget(
        telemetry.wrap(
          Builder(
            builder: (_) {
              builds++;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(telemetry.running, isFalse);

      await tester.runAsync(() async {
        await settings.answer(allow: true, replay: true);
        await pumpEventQueue();
      });
      expect(telemetry.running, isTrue);
      await tester.pump();

      expect(sizes, [const Size(800, 600)]);
      expect(builds, 1, reason: 'the app under it is not built again');
    });

    test('hands the app back untouched with no DSN', () {
      // The same promise `navigatorObservers` makes: a build nobody reports
      // from carries no wrapper at all.
      const child = SizedBox.shrink();
      final Widget wrapped = build(dsn: '').wrap(child);

      expect(wrapped, same(child));
    });
  });

  group('the switch', () {
    test('turning it off stops the SDK', () async {
      final telemetry = build();
      await telemetry.start();

      await settings.setShareLogs(false);
      await pumpEventQueue();

      expect(telemetry.running, isFalse);
      expect(sdk.closes, 1);
      expect(
        installedSinks,
        isEmpty,
        reason: 'a sink was wired where nothing should have wired one',
      );
    });

    test('and turning it back on starts it again', () async {
      // The bug this file exists for. The listener used to come off in
      // `stop()`, so this second toggle reached nobody: the row showed on, the
      // preference persisted as on, and nothing reported until a restart.
      final telemetry = build();
      await telemetry.start();
      await settings.setShareLogs(false);
      await pumpEventQueue();

      await settings.setShareLogs(true);
      await pumpEventQueue();

      expect(telemetry.running, isTrue);
      expect(sdk.inits, 2);
      expect(allSinksInstalled, isTrue);
    });

    test('the replay switch brings the SDK back up with the new rate', () async {
      // The rates are read once, by `init`.
      // So `_reconcile` applies a replay change by calling `stop`, and the
      // main switch - still on - is what brings it back through
      // `_settleAgainIfTheSwitchMoved`. That second half is implicit, which is
      // why it is asserted here rather than trusted: a reading of the code
      // that stops at `stop` would conclude this turns reporting off.
      final telemetry = build();
      await telemetry.start();
      expect(sdk.options!.replay.onErrorSampleRate, 1.0);

      await settings.setShareReplay(false);
      await pumpEventQueue();

      expect(telemetry.running, isTrue, reason: 'reporting stayed on');
      expect(sdk.inits, 2, reason: 'the SDK came back up');
      // Without this a second `init` on top of a live hub would pass, which is
      // this file's own second historical bug.
      expect(sdk.closes, 1, reason: 'it went down before it came back');
      expect(sdk.rates, [1.0, 0.0]);
      expect(allSinksInstalled, isTrue);
    });

    // Where nothing records, a restart is a frozen window for no reason.
    test('and does nothing where no replay can record', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final telemetry = build();
      await telemetry.start();
      expect(sdk.options!.replay.onErrorSampleRate, 0.0);

      await settings.setShareReplay(false);
      await pumpEventQueue();
      await settings.setShareReplay(true);
      await pumpEventQueue();

      expect(telemetry.running, isTrue);
      expect(sdk.inits, 1);
      expect(sdk.closes, 0);
    });

    test('the replay switch brings it back up when switched back on', () async {
      // The other direction, which is the one that *starts* recording - and
      // the only one a user who switched replay off ever exercises again.
      SharedPreferences.setMockInitialValues(<String, Object>{
        ...answeredYes,
        'diagnostics.record_screen': false,
      });
      final telemetry = build();
      await telemetry.start();
      expect(sdk.rates, [0.0]);

      await settings.setShareReplay(true);
      await pumpEventQueue();

      expect(telemetry.running, isTrue);
      expect(sdk.rates, [0.0, 1.0]);
      expect(allSinksInstalled, isTrue);
    });

    test('a replay switch whose shutdown fails stops rather than looping', () async {
      // `_tearDown` leaves `_running` true when the close fails, on purpose,
      // so the switch cannot claim something that did not happen. Applying a
      // replay change means calling `stop` while the main switch still says
      // on. Those two together had no end: the failed stop left the same
      // disagreement, and `stop`'s `finally` reconciled straight back into it.
      //
      // Not a spin - each cycle is synchronous work plus a microtask, so the
      // event queue is never reached and no timer fires. A `Timeout` on this
      // test could not have caught it; the fake's `closeThrowsLimit` is what
      // keeps a regression here from wedging the run.
      final telemetry = build();
      await telemetry.start();
      sdk.closeThrows = StateError('the native layer would not go down');
      sdk.closeThrowsLimit = 4;

      await settings.setShareReplay(false);
      await pumpEventQueue();

      expect(sdk.closes, 1, reason: 'one attempt, not one per microtask');
      expect(telemetry.running, isTrue, reason: 'the close did not happen');
      // And the switch still works afterwards: putting it back where the SDK
      // actually is drops the latch, so a later genuine change is applied.
      await settings.setShareReplay(true);
      await pumpEventQueue();
      expect(sdk.closes, 1, reason: 'nothing to do, the SDK has this rate');
    });

    test('a replay tap during a start is not dropped', () async {
      // `_settlingTowardReplay`'s entire reason to exist. `_reconcile` declines
      // to act while `_settling`, so a tap landing after the plan was built
      // would otherwise be lost - and lost in the direction that keeps
      // recording with the switch off. Toggling from inside the injected
      // `init` puts the tap exactly in that window.
      //
      // Deleting the branch leaves `inits` at 1, which is what this asserts
      // against; every other case in this file reaches it while idle and so
      // passes either way.
      var toggled = false;
      final telemetry = build(
        init: (configure) async {
          await sdk.init(configure);
          if (!toggled) {
            toggled = true;
            await settings.setShareReplay(false);
          }
        },
      );

      await telemetry.start();
      await pumpEventQueue();

      expect(sdk.inits, 2, reason: 'the tap was picked up after the start');
      expect(sdk.rates, [1.0, 0.0], reason: 'and it carried the new rate');
      expect(telemetry.running, isTrue);
    });

    test('nor is turning sharing off during one', () async {
      var toggled = false;
      final telemetry = build(
        init: (configure) async {
          await sdk.init(configure);
          if (toggled) return;
          toggled = true;
          await settings.setShareLogs(false);
        },
      );

      await telemetry.start();
      await pumpEventQueue();

      expect(sdk.inits, 1);
      expect(sdk.closes, 1, reason: 'the last word was no');
      expect(telemetry.running, isFalse);
    });

    test('the replay switch does nothing while sharing is off', () async {
      // Nothing is running for a replay to be attached to, so there is no
      // reason to bring an SDK up to tell it about one. The Diagnostics screen
      // leaves the row out in this state for the same reason.
      //
      // Seeded **off** and switched **on**, which is what makes this a test.
      // The other way round there is nothing to reconcile - `_runningWithReplay`
      // is still at its initialiser because `start()` bailed - so three
      // separate guards each make it a no-op and the case passed with the whole
      // replay branch deleted.
      SharedPreferences.setMockInitialValues(<String, Object>{
        'diagnostics.consent': false,
        'diagnostics.record_screen': false,
      });
      final telemetry = build();
      await telemetry.start();
      expect(sdk.inits, 0);

      await settings.setShareReplay(true);
      await pumpEventQueue();

      expect(telemetry.running, isFalse);
      expect(sdk.inits, 0);
    });

    test('a build that launched with it off can still turn it on', () async {
      // The mirror case: `start()` returned before the listener was ever
      // registered, so for a user who opted out last session the switch was
      // inert for the whole of the next one.
      SharedPreferences.setMockInitialValues(answeredNo);
      final telemetry = build();
      await telemetry.start();
      expect(telemetry.running, isFalse);

      await settings.setShareLogs(true);
      await pumpEventQueue();

      expect(telemetry.running, isTrue);
      expect(allSinksInstalled, isTrue);
    });

    test('a notify that changed nothing does not restart the SDK', () async {
      final telemetry = build();
      await telemetry.start();

      await settings.setShareLogs(true);
      await pumpEventQueue();

      expect(sdk.inits, 1, reason: 'already on, so nothing to do');
      expect(sdk.closes, 0);
    });
  });

  // The property `build`'s teardown rests on, asserted rather than assumed.
  //
  // Four cases, doing two jobs. The first two prove that latching an instance
  // is worth anything - a `Telemetry` closed for exit cannot start, and cannot
  // be made to start by the switch moving - without which registering
  // `closeForExit` as a teardown would be a gesture. The other two pin its
  // limits, and both came out of measurement rather than reading: the latch
  // does not take the hooks off, and it does not stop a transition already in
  // flight.
  //
  // Deterministic, unlike the flake: the latch is a plain one-way flag, read
  // at exactly two places - `start`'s entry guard and `_reconcile`.
  //
  // **#423, reproduced.** Substitute the `stop` the issue itself suggests for
  // `closeForExit` in `build`'s teardown *and* drop the pump, and the file
  // fails on the very case the issue quotes - `a build with no DSN installs
  // nothing and says why once` - with four sinks in the set. `stop()`'s
  // `finally` runs `_settleAgainIfTheSwitchMoved` against
  // `_settlingToward == false` while the switch still says on, so it
  // reconciles, fire-and-forgets a fresh `start()`, and that
  // `_wireSinks(on: true)` lands in the next case after `resetTelemetrySinks`
  // has run. The issue's suggested patch causes what it was meant to fix.
  //
  // Which also says which half does the work. Measured, all four ways:
  //
  //  * `stop` without the pump - red, the above;
  //  * `stop` with the pump - green, because the leak lands in the teardown
  //    and the declared `resetTelemetrySinks` clears up after it;
  //  * `closeForExit` without the pump - green, because nothing in these
  //    cases is in flight for it to drain;
  //  * both - what is here.
  //
  // So the **pump** is what stops a leak reaching another case, and the latch
  // is what stops a new transition starting at all. Each alone happens to be
  // enough for today's cases, for opposite reasons; neither is redundant.
  //
  // What none of this proves is that the flake is gone. Five mutations were
  // killed - dropping the latch check in `start` and in `_reconcile`, giving
  // `closeForExit` an unconditional `_tearDown`, making [installedSinks]
  // always report nothing, and taking the `closeForExit` out of the last case
  // - and three survive: removing the pump, removing the latch, and removing
  // the whole teardown. They survive because nothing deterministic puts a
  // transition in flight across a case boundary, which is exactly why the
  // flake fired once on CI and never again.
  group('closed for exit', () {
    test('cannot be started again', () async {
      final telemetry = build();
      await quietlyAsync(telemetry.closeForExit);

      await quietlyAsync(telemetry.start);
      await pumpEventQueue();

      expect(sdk.inits, 0, reason: 'the latch is checked before the init');
      expect(telemetry.running, isFalse);
      expect(
        installedSinks,
        isEmpty,
        reason:
            '_wireSinks is the only writer of these, and start never '
            'reached it',
      );
    });

    test('stops following the switch', () async {
      // The path that matters for #423: `_reconcile` is a listener, it ends in
      // a fire-and-forget `_guard(..., start)`, and `_wireSinks` is the only
      // thing in lib/ that writes any of the six sinks. So "the switch moved
      // after the case ended" is the one route by which a finished case could
      // start a transition that lands inside another case, and the latch is
      // what closes it.
      final telemetry = build();
      await telemetry.start();
      expect(allSinksInstalled, isTrue, reason: 'arrangement, not the claim');

      await quietlyAsync(telemetry.closeForExit);
      // Asserted before the switch moves, so the count below cannot be blamed
      // on the switch when it was `closeForExit` that closed.
      expect(
        sdk.closes,
        0,
        reason: 'nothing was batched, so closeForExit closed nothing',
      );

      await settings.setShareLogs(false);
      await settings.setShareLogs(true);
      await pumpEventQueue();

      // Neither direction moved anything: `_reconcile` returns at the latch
      // before it reaches its own `_guard`, so the switch going off did not
      // even close the SDK, let alone bring it back.
      expect(sdk.inits, 1, reason: 'a closed instance started a second SDK');
      expect(sdk.closes, 0, reason: 'a closed instance acted on the switch');
    });

    test('with nothing batched, leaves the sinks wired', () async {
      // Measured while fixing #423, and it is why `resetTelemetrySinks` stays
      // in the declared `tearDown` and why `build`'s `addTearDown` has to run
      // before it rather than instead of it.
      //
      // `closeForExit` returns at `!_batchedSinceStart` without reaching
      // `_tearDown`, so nothing calls `_wireSinks(on: false)`. The instance is
      // latched - it can start nothing further - and all six of its hooks are
      // still sitting in the statics.
      //
      // Only on this path, and the name says so: once anything has been
      // batched `closeForExit` does reach `_tearDown` and is a reset as well.
      // Five of the cases above it take that branch from this very teardown -
      // measured. So latching is necessary and not sufficient, and the
      // declared `resetTelemetrySinks` is the other half.
      final telemetry = build();
      await telemetry.start();
      expect(allSinksInstalled, isTrue, reason: 'arrangement');

      await quietlyAsync(telemetry.closeForExit);

      expect(
        installedSinks,
        hasLength(6),
        reason:
            'if closeForExit ever starts taking the hooks off, this case is '
            'the one that should fail - and the comment above it is what '
            'needs rewriting, not the assertion',
      );
    });

    test('closes the SDK when a USB failure was counted', () async {
      // Any counter makes the flush worth it. In the app this one comes from
      // Android, where no exit flushes.
      final telemetry = build();
      await telemetry.start();
      flipperUsbFaultSink!(
        const FlipperUsbFault(
          operation: FlipperUsbOperation.write,
          kind: FlipperUsbFaultKind.timeout,
          driver: 'usb_serial CdcAcm',
          elapsed: Duration(seconds: 2),
        ),
      );

      await quietlyAsync(telemetry.closeForExit);

      expect(sdk.closes, 1);
    });

    test('does not stop a transition already in flight', () async {
      // The limit of the fix, pinned so it is a known gap rather than a
      // surprise, and the one shape still able to do what #423 describes.
      //
      // `start` reads `_closedForExit` once, in its entry guard, and never
      // again across `settings.load()`, `BuildIdentity.resolve()` or `_init`.
      // For a transition parked in any of those `_running` is still false, so
      // `closeForExit` returns at its own first gate - and the transition then
      // finishes and wires all six. Wider than `closeForExit`'s own doc,
      // which speaks only of one "already past `_init`": a start parked in
      // `settings.load()` does the same.
      //
      // A deterministic stand-in for the race: the init waits on a completer,
      // so the transition is parked inside `_init` with `_running` false.
      final gate = Completer<void>();
      final telemetry = build(init: (_) => gate.future);

      final starting = telemetry.start();
      await pumpEventQueue();
      await quietlyAsync(telemetry.closeForExit);
      expect(
        installedSinks,
        isEmpty,
        reason: 'still parked inside the init, so nothing is wired yet',
      );

      gate.complete();
      await quietlyAsync(() => starting);
      await pumpEventQueue();

      expect(
        installedSinks,
        hasLength(6),
        reason:
            'the transition in flight did not finish, so this case is no '
            'longer about the gap it is named for',
      );

      // And the latch did take hold, which is what makes the above a *limit*
      // of it rather than a fact about `start` alone. Without this, deleting
      // the `closeForExit` call leaves the case green - review found exactly
      // that.
      //
      // The switch is the observable: the transition left `_running` true, so
      // flipping sharing off is a disagreement `_reconcile` would act on by
      // fire-and-forgetting `stop`, which would reach `shutdown`. A second
      // `start()` would prove nothing here - `_running` refuses it before the
      // latch is even read - and `sdk.inits` never moves at all, because this
      // case supplied its own init.
      await settings.setShareLogs(false);
      await pumpEventQueue();

      expect(
        sdk.closes,
        0,
        reason: 'the latch did not keep _reconcile from acting on the switch',
      );
    });
  });
}
