// What a build decides before anything leaves it.
//
// `Telemetry.start` is not driven here: `telemetry_lifecycle_test.dart` does
// that. The decision it acts on is what this covers: the three reasons nothing
// is sent, the release name 0014 §5 pins, the tags §3 asks for, and the
// scrubber §6 puts in front of every event.
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/build_identity.dart';
import 'package:qunleashed/services/telemetry/scrub.dart';
import 'package:qunleashed/services/telemetry/options.dart';
import 'package:qunleashed/services/telemetry/settings.dart';
import 'package:qunleashed/services/telemetry/plan.dart';
import 'package:qunleashed/services/telemetry/scrub_event.dart';
import 'package:qunleashed/services/telemetry/telemetry.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'diagnostics_prefs.dart';
import 'refusing_prefs.dart';
import 'sentry_capture.dart';
import 'unopenable_prefs.dart';

/// Full SHAs, because that is what the define carries and what a tag has to
/// hold: the seven-character form is for a person reading a line, not for a
/// key Sentry resolves against three repositories.
const String appSha = '1111111111111111111111111111111111111111';
const String libSha = '2222222222222222222222222222222222222222';
const String ufbtSha = '3333333333333333333333333333333333333333';

BuildStamp _stamp({
  String version = '0.15.0',
  String build = '108080',
  BuildChannel channel = BuildChannel.dev,
  String commit = appSha,
  String flipperlibCommit = '',
  String dartufbtCommit = '',
}) => BuildStamp(
  version: version,
  build: build,
  channel: channel,
  commit: commit,
  flipperlibCommit: flipperlibCommit,
  dartufbtCommit: dartufbtCommit,
);

TelemetryPlan _plan({
  String dsn = 'https://key@o1.ingest.de.sentry.io/2',
  bool? consent = true,
  bool shareReplay = true,
  BuildStamp? stamp,
}) => TelemetryPlan(
  dsn: dsn,
  consent: consent,
  shareReplay: shareReplay,
  stamp: stamp ?? _stamp(),
);

void main() {
  group('whether anything is sent', () {
    test('a DSN and a yes is the only combination that reports', () {
      expect(_plan().why, isNull);
    });

    test('no DSN compiled in says so rather than failing', () {
      expect(_plan(dsn: '').why, contains('no DSN'));
    });

    test('the switch off is reported as the switch, not as a missing DSN', () {
      // The two reasons are told apart on purpose: one is a build nobody gave
      // a DSN to, which is every local run, and the other is the user's
      // answer. A single "not reporting" would make a developer go looking
      // for a define they had already passed.
      expect(_plan(consent: false).why, contains('Settings'));
    });

    test('a user nobody has asked is told apart from one who said no', () {
      // Both send nothing. What differs is what somebody reading the log of a
      // silent build should do about it.
      expect(_plan(consent: null).why, contains('not answered'));
    });

    test('no DSN wins over the answer, because it is the cheaper one', () {
      expect(_plan(dsn: '', consent: false).why, contains('no DSN'));
      expect(_plan(dsn: '', consent: null).why, contains('no DSN'));
    });
  });

  // The release name itself is formatted by `BuildStamp.sentryRelease` and
  // pinned in `build_identity_test.dart`, where 0014 §4 keeps the one place
  // that turns a trigger into an identity. What belongs here is that the plan
  // carries the three fields and does not recompute any of them.
  group('what the build calls itself', () {
    test('release, dist and environment come off the stamp', () {
      final plan = _plan();
      expect(plan.release, 'qunleashed@0.15.0-dev+108080');
      expect(plan.dist, '108080');
      expect(plan.environment, 'dev');
    });

    test('the channel reaches the environment, not only the version', () {
      // `environment` is what a Sentry filter is actually built on, and a
      // local build arriving as `production` is the mistake worth pinning.
      expect(
        _plan(stamp: _stamp(channel: BuildChannel.local)).environment,
        'local',
      );
    });
  });

  group('the navigator observer', () {
    test('a build with no DSN carries none at all', () {
      // An app nobody is reporting from should not be watching its own
      // navigation.
      final telemetry = Telemetry(settings: DiagnosticsSettings(), dsn: '');
      expect(telemetry.configured, isFalse);
      expect(telemetry.navigatorObservers, isEmpty);
    });

    test('a configured build carries one', () {
      // This is what the previous version of this file could not assert, and
      // its absence is why the one below passed for the wrong reason: with no
      // DSN the list is `const []`, const lists are canonicalized, and
      // `same()` therefore held even with the `late final` replaced by a
      // plain getter. The mechanism the test named was removable without
      // failing it.
      final telemetry = Telemetry(
        settings: DiagnosticsSettings(),
        dsn: 'https://key@o1.ingest.de.sentry.io/2',
      );
      expect(telemetry.configured, isTrue);
      expect(telemetry.navigatorObservers, hasLength(1));
      expect(
        telemetry.navigatorObservers.single,
        isA<SentryNavigatorObserver>(),
      );
    });

    test('and builds it once, however often the list is read', () {
      // `MaterialApp` is rebuilt on every theme and locale change and reads
      // this each time. A fresh observer per accent colour would start a new
      // trace on each, which is what `late final` prevents - and with a real
      // DSN the list is not const, so `same()` now means something.
      final telemetry = Telemetry(
        settings: DiagnosticsSettings(),
        dsn: 'https://key@o1.ingest.de.sentry.io/2',
      );
      expect(telemetry.navigatorObservers, same(telemetry.navigatorObservers));
    });
  });

  group('where undelivered crashes are kept', () {
    test('the plan carries the path it was given', () {
      final plan = TelemetryPlan(
        dsn: 'https://key@o1.ingest.de.sentry.io/2',
        consent: true,
        shareReplay: true,
        stamp: _stamp(),
        nativeDatabasePath: '/support/sentry-native',
      );
      expect(plan.nativeDatabasePath, '/support/sentry-native');
    });

    test('null is a producible state, and means the SDK default', () {
      // The fallback when `getApplicationSupportDirectory` will not answer. A
      // crash report in an awkward place beats no crash report, so this is
      // null rather than a guess at a path.
      expect(_plan().nativeDatabasePath, isNull);
    });
  });

  group('the tags 0014 §3 asks for', () {
    test('the version and three commits when all are known', () {
      final plan = _plan(
        stamp: _stamp(
          commit: appSha,
          flipperlibCommit: libSha,
          dartufbtCommit: ufbtSha,
        ),
      );
      expect(plan.tags, {
        'version': '0.15.0',
        'commit': appSha,
        'flipperlib': libSha,
        'dartufbt': ufbtSha,
      });
    });

    test('an unknown commit is absent rather than blank', () {
      // A tag present and empty reads, in a filter, as a build that was asked
      // and had nothing to say - which is what a broken define looks like too.
      // The submodule commits are legitimately missing outside CI.
      final plan = _plan(
        stamp: _stamp(commit: '', flipperlibCommit: libSha),
      );
      expect(plan.tags.keys, ['version', 'flipperlib']);
    });

    test('a build nothing told says nothing', () {
      final plan = _plan(
        stamp: _stamp(version: '', build: '', commit: ''),
      );
      expect(plan.tags, isEmpty);
    });

    test('they reach a transaction, and the scrubber leaves them', () async {
      final sent = await captureTransactions();
      await tagScope(_plan());
      await Sentry.startTransaction('page', 'navigation').finish();
      await Sentry.close();

      expect(scrubTransaction(sent.single).toJson()['tags'], {
        'version': '0.15.0',
        'commit': appSha,
      });
    });
  });

  group('the answer', () {
    setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    Future<DiagnosticsSettings> read(Map<String, Object> stored) async {
      SharedPreferences.setMockInitialValues(stored);
      final settings = DiagnosticsSettings();
      await settings.load();
      return settings;
    }

    test('nothing is shared before anything has been read', () {
      final settings = DiagnosticsSettings();
      expect(settings.consent, isNull);
      expect(settings.shareLogs, isFalse);
      expect(settings.shareReplay, isFalse);
    });

    test('nor after a read of a store that has never been written', () async {
      final settings = await read({});
      expect(settings.loaded, isTrue);
      expect(settings.consent, isNull);
      expect(settings.shareLogs, isFalse);
    });

    test('an answer to the old notice is not an answer to this one', () async {
      // Both ways round: that notice said sharing was already on, so neither
      // leaving it nor turning it off answered what is asked now.
      for (final old in [true, false]) {
        final settings = await read({
          'diagnostics.share_logs': old,
          'diagnostics.notice_shown': true,
        });
        expect(settings.consent, isNull, reason: 'share_logs was $old');
      }
    });

    test(
      'the recording is offered on, except to who had turned it off',
      () async {
        expect((await read({})).offerReplay, isTrue);
        expect(
          (await read({'diagnostics.share_replay': true})).offerReplay,
          isTrue,
        );
        final off = await read({'diagnostics.share_replay': false});
        expect(off.offerReplay, isFalse);
        expect(off.consent, isNull, reason: 'and is asked all the same');
      },
    );

    test('nor where the store that would say so did not open', () async {
      useUnopenablePrefs();
      final settings = DiagnosticsSettings();
      await settings.load();
      expect(settings.offerReplay, isFalse);
    });

    test('reads back either answer', () async {
      expect((await read(answeredYes)).consent, isTrue);
      expect((await read(answeredNo)).consent, isFalse);
    });

    test('a stored value of the wrong type is a question again', () async {
      final settings = await read({'diagnostics.consent': 'yes'});
      expect(settings.consent, isNull);
      expect(settings.shareLogs, isFalse);
    });

    test('a store that will not open is a question again', () async {
      useUnopenablePrefs();
      final settings = DiagnosticsSettings();
      await settings.load();
      expect(settings.loaded, isFalse, reason: 'the read really did fail');
      expect(settings.shareLogs, isFalse);
    });

    test('Allow stores both halves, and says so once', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final settings = await read({});
      // What `Telemetry` sees from inside the notification is what it starts
      // with, so it is what each half has to be right about.
      final seen = <(bool, bool)>[];
      settings.addListener(
        () => seen.add((settings.shareLogs, settings.shareReplay)),
      );

      await settings.answer(allow: true, replay: false);

      expect(seen, [(true, false)]);
      expect(await onDisk(), {
        'diagnostics.consent': true,
        'diagnostics.record_screen': false,
      });
    });

    test(
      'refusing refuses the recording too, whatever its switch said',
      () async {
        // Or turning sharing on in Settings a month later would start one.
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        final settings = await read({});

        await settings.answer(allow: false, replay: true);
        await settings.setShareLogs(true);

        expect(settings.shareReplay, isFalse);
        expect(await onDisk(), {
          'diagnostics.consent': true,
          'diagnostics.record_screen': false,
        });
      },
    );

    test('a desktop is not asked about a recording and stores none', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final settings = await read({});

      await settings.answer(allow: true, replay: true);

      expect(settings.shareReplay, isFalse);
      expect(await onDisk(), {'diagnostics.consent': true});
    });

    test('a yes to a recording from before the question starts none', () async {
      // Reached in Settings, with the window gone and nothing answered in it.
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final settings = await read({'diagnostics.share_replay': true});

      await settings.setShareLogs(true);

      expect(settings.shareReplay, isFalse);
    });

    test('a consent nobody gave the recording to does not record', () async {
      final settings = await read({'diagnostics.consent': true});
      expect(settings.shareLogs, isTrue);
      expect(settings.shareReplay, isFalse);
    });

    test('a recording choice that would not store leaves the question open, '
        'or the next launch would record who said no', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      useRefusingPrefs({
        'diagnostics.record_screen': true,
      }, 'diagnostics.record_screen');
      final settings = DiagnosticsSettings();
      await settings.load();

      await settings.answer(allow: true, replay: false);
      expect(settings.answerLost, isTrue);

      SharedPreferences.resetStatic();
      expect(await onDisk(), {'diagnostics.record_screen': true});
    });

    test(
      'a no is stored even where its recording choice was refused',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        useRefusingPrefs(answeredYes, 'diagnostics.record_screen');
        final settings = DiagnosticsSettings();

        await settings.answer(allow: false, replay: false);

        expect((await onDisk())['diagnostics.consent'], isFalse);
        expect(settings.answerLost, isFalse);
      },
    );

    test('an answer that was lost is not, once a later one stores', () async {
      useRefusingPrefs();
      final settings = DiagnosticsSettings();
      await settings.load();
      await settings.answer(allow: true, replay: true);
      expect(settings.answerLost, isTrue);

      SharedPreferences.setMockInitialValues(<String, Object>{});
      SharedPreferences.resetStatic();
      await settings.setShareLogs(false);
      expect(settings.answerLost, isFalse);
    });

    test('off from Settings outlives a read that finds an older yes', () async {
      useUnopenablePrefs();
      final settings = DiagnosticsSettings();
      await settings.load();
      await settings.setShareLogs(false);

      SharedPreferences.setMockInitialValues(answeredYes);
      SharedPreferences.resetStatic();
      await settings.load();

      expect(settings.loaded, isTrue, reason: 'or this proves nothing');
      expect(settings.consent, isFalse);
    });

    test('an answer that stored is not called lost', () async {
      final settings = await read({});
      await settings.answer(allow: true, replay: true);
      expect(settings.answerLost, isFalse);
    });

    test('turning it off outlives a yes that is still being written', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final settings = await read({});

      await Future.wait([
        settings.answer(allow: true, replay: true),
        settings.setShareLogs(false),
      ]);

      expect(settings.consent, isFalse);
      expect((await onDisk())['diagnostics.consent'], isFalse);
    });

    test('no recording without sharing, whatever is stored', () async {
      final settings = await read({
        'diagnostics.consent': false,
        'diagnostics.record_screen': true,
      });
      expect(settings.shareReplay, isFalse);
      // The choice itself is kept for when sharing is turned on again.
      await settings.setShareLogs(true);
      expect(settings.shareReplay, isTrue);
    });

    test('an answer outlives a read that finishes after it', () async {
      // The store would not open at launch, the question was asked anyway, and
      // the next read is the one `Telemetry.start` makes from inside the tap -
      // ahead of the write.
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final settings = DiagnosticsSettings();
      late Future<void> reading;
      settings.addListener(() => reading = settings.load());

      final answering = settings.answer(allow: true, replay: true);
      await reading;
      expect(settings.shareLogs, isTrue);
      expect(settings.shareReplay, isTrue);

      await answering;
      expect(await onDisk(), answeredYes);
    });

    test('the Settings switch moves the same key, and notifies', () async {
      final settings = await read(answeredYes);
      var notified = 0;
      settings.addListener(() => notified += 1);

      await settings.setShareLogs(false);

      expect(notified, 1);
      expect(settings.consent, isFalse);
      expect((await onDisk())['diagnostics.consent'], isFalse);
    });

    test('and is an answer where there was none', () async {
      // Off is where it already stood, so this is the direction a guard on
      // the value it shows would swallow.
      final settings = await read({});
      await settings.setShareLogs(false);
      expect(settings.consent, isFalse);
      expect(await onDisk(), {'diagnostics.consent': false});
    });

    test('setting it to what it already is notifies nobody', () async {
      // `Telemetry` reconciles from this notification, so a redundant one
      // would close and reopen the SDK on every unrelated rebuild.
      final settings = await read(answeredYes);
      var notified = 0;
      settings.addListener(() => notified += 1);
      await settings.setShareLogs(true);
      expect(notified, 0);
    });
  });

  group('the scrubber in front of every event', () {
    setUp(() => Scrub.debugUseHomes([r'C:\Users\Myte']));
    tearDown(() => Scrub.debugUseHomes(null));

    test('takes the account name out of an event message', () {
      final event = SentryEvent(
        message: SentryMessage(r'could not open C:\Users\Myte\dict.nfc'),
      );
      expect(
        scrubEvent(event).message?.formatted,
        r'could not open ~\<name>.nfc',
      );
    });

    test('takes it out of every exception value', () {
      final event = SentryEvent(
        exceptions: [
          SentryException(
            type: 'FileSystemException',
            value: r"path = 'C:\Users\Myte\a'",
          ),
          SentryException(
            type: 'FileSystemException',
            value: r"path = 'C:\Users\Myte\b'",
          ),
        ],
      );
      expect(scrubEvent(event).exceptions?.map((e) => e.value), [
        r"path = '~\a'",
        r"path = '~\b'",
      ]);
    });

    test('takes it out of a breadcrumb message and its string data', () {
      final event = SentryEvent(
        breadcrumbs: [
          Breadcrumb(
            message: r'read C:\Users\Myte\log.txt',
            data: <String, dynamic>{
              'path': r'C:\Users\Myte\log.txt',
              'bytes': 12,
            },
          ),
        ],
      );
      final crumb = scrubEvent(event).breadcrumbs!.single;
      expect(crumb.message, r'read ~\<name>.txt');
      expect(crumb.data?['path'], r'~\<name>.txt');
      // Left alone rather than stringified: a scrubber that rewrites types is
      // a scrubber that changes what the event means.
      expect(crumb.data?['bytes'], 12);
    });

    test('scrubs unmodifiable breadcrumb data without mutating it', () {
      const constData = <String, dynamic>{
        'path': r'C:\Users\Myte\log.txt',
        'bytes': 12,
        'nested': <String, dynamic>{'file': r'C:\Users\Myte\a.nfc'},
        'items': <Object?>[r'C:\Users\Myte\b.nfc', 42],
      };
      final originalMutable = <String, dynamic>{
        'path': r'C:\Users\Myte\mutable.txt',
      };
      final unmodifiable = Map<String, dynamic>.unmodifiable({
        'path': r'C:\Users\Myte\unmod.txt',
      });
      final event = SentryEvent(
        breadcrumbs: [
          Breadcrumb(data: constData),
          Breadcrumb(data: unmodifiable),
          Breadcrumb(data: originalMutable),
          Breadcrumb(data: const <String, dynamic>{}),
        ],
      );

      final crumbs = scrubEvent(event).breadcrumbs!;
      expect(crumbs[0].data, {
        'path': r'~\<name>.txt',
        'bytes': 12,
        'nested': {'file': r'~\<name>.nfc'},
        'items': [r'~\<name>.nfc', 42],
      });
      expect(crumbs[0].data, isNot(same(constData)));
      expect(crumbs[1].data, {'path': r'~\<name>.txt'});
      expect(crumbs[1].data, isNot(same(unmodifiable)));
      expect(crumbs[2].data, {'path': r'~\<name>.txt'});
      expect(crumbs[2].data, isNot(same(originalMutable)));
      expect(originalMutable['path'], r'C:\Users\Myte\mutable.txt');
      expect(crumbs[3].data, isEmpty);
    });

    test('an event with none of the four carriers survives untouched', () {
      final event = SentryEvent();
      expect(scrubEvent(event), same(event));
      expect(event.message, isNull);
    });

    test('nothing is dropped: the scrubber edits, it does not filter', () {
      // `beforeSend` returning null drops the event. A scrubber that did that
      // on a message it did not recognise would lose exactly the failures
      // nobody has seen before.
      final event = SentryEvent(message: SentryMessage('nothing to redact'));
      expect(scrubEvent(event), same(event));
      expect(event.message?.formatted, 'nothing to redact');
    });
  });

  // The two channels `scrubEvent` does not reach, and which had no test of
  // their own at all. The SDK routes the three event classes to three
  // different hooks, so "the scrubber runs in front of every event" was only
  // ever asserted for one of them - and each of these is a second layer whose
  // own doc says the first one already scrubbed, which is an invitation to
  // delete it. Deleting either left the whole suite green before this group.
  group('the other two hooks', () {
    setUp(() => Scrub.debugUseHomes([r'C:\Users\Myte']));
    tearDown(() => Scrub.debugUseHomes(null));

    test('a Sentry log body is scrubbed', () {
      final log = SentryLog(
        timestamp: DateTime.utc(2026),
        traceId: SentryId.newId(),
        level: SentryLogLevel.error,
        body: r'[CLI] could not open C:\Users\Myte\badge.nfc',
        attributes: const <String, SentryAttribute>{},
      );

      expect(scrubLog(log).body, r'[CLI] could not open ~\<name>.nfc');
    });

    test('a log with nothing to redact comes back as it went in', () {
      final log = SentryLog(
        timestamp: DateTime.utc(2026),
        traceId: SentryId.newId(),
        level: SentryLogLevel.warn,
        body: '[RPC] rx unmatched frame',
        attributes: const <String, SentryAttribute>{},
      );

      expect(scrubLog(log).body, '[RPC] rx unmatched frame');
    });

    test(
      "a span's description is scrubbed, and its string data with it",
      () async {
        // Through a real hub, because `SentrySpan` cannot be built from outside
        // the package: its `tracer` is `@internal` and so is
        // `SentryTransaction`'s. The payload is read as JSON for the reason
        // `sentry_capture.dart` gives - it is literally what Sentry receives.
        //
        // `spans` is what `scrubEvent` cannot reach, and it is where every
        // `traced` fact and every HTTP target lives.
        final sent = await captureTransactions();

        final transaction = Sentry.startTransaction('ext-read', 'storage.read');
        final span = transaction.startChild('storage.read')
          ..setData('path', r'C:\Users\Myte\badge.nfc')
          ..setData('bytes', 512);
        // On the context, because that is the only mutable spelling.
        span.context.description = r'reading C:\Users\Myte\badge.nfc';
        await span.finish();
        await transaction.finish();
        await Sentry.close();

        // Through the app's own hook, so one that drops or skips the scrub
        // fails here as well as a scrub that misses.
        final scrubbed = await appOptions().beforeSendTransaction!(
          sent.single,
          Hint(),
        );
        final child = scrubbed!.childSpans.single;
        expect(child['description'], r'reading ~\<name>.nfc');
        final data = child['data'] as Map<String, dynamic>;
        expect(data['path'], r'~\<name>.nfc');
        // Left alone rather than stringified, for the reason the breadcrumb
        // case above gives.
        expect(data['bytes'], 512);
      },
    );
  });

  group('where replay can record', () {
    // `DiagnosticsSettings.replaySupported` mirrors the SDK's `supportsReplay`
    // by hand, because that member is `@internal` with no public accessor in
    // 10.10.0 either. A test cannot catch the SDK *adding* a platform -
    // nothing can, short of the upstream API - but it can pin the shape, so a
    // careless edit does not silently hide the row on a phone, or show it on a
    // desktop where applying a rate would cost a native close for nothing.
    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      DiagnosticsSettings.debugIosVersion = null;
    });

    test('is the two platforms the recorder exists on', () {
      for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
        debugDefaultTargetPlatformOverride = platform;
        expect(
          DiagnosticsSettings.replaySupported,
          isTrue,
          reason: '$platform',
        );
      }
    });

    test('but not on an iOS whose keyboard is part of the app', () async {
      SharedPreferences.setMockInitialValues(answeredYes);
      final settings = DiagnosticsSettings();
      addTearDown(settings.dispose);
      await settings.load();
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      for (final (version, apart) in [
        ('Version 15.8.4 (Build 19H390)', false),
        ('Version 16.7.12 (Build 20H364)', false),
        ('Version 17.0 (Build 21A329)', true),
        ('Версія 27.2.1 (Складання 25C80)', true),
        // Nothing to go by is not a yes.
        ('', false),
      ]) {
        DiagnosticsSettings.debugIosVersion = version;
        expect(DiagnosticsSettings.replaySupported, apart, reason: version);
        expect(settings.shareReplay, apart, reason: version);
      }
    });

    test('and a yes stored where it could is no yes where it cannot', () async {
      SharedPreferences.setMockInitialValues(answeredYes);
      final settings = DiagnosticsSettings();
      addTearDown(settings.dispose);
      await settings.load();
      expect(settings.shareReplay, isTrue);

      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      expect(settings.shareReplay, isFalse);
      expect(settings.shareLogs, isTrue, reason: 'the rest of the yes stands');
    });

    test('and nowhere else', () {
      for (final platform in [
        TargetPlatform.windows,
        TargetPlatform.linux,
        TargetPlatform.macOS,
        TargetPlatform.fuchsia,
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        expect(
          DiagnosticsSettings.replaySupported,
          isFalse,
          reason: '$platform',
        );
      }
    });
  });
}
