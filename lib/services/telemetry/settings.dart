import 'dart:io' show Platform;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb, visibleForTesting;

import '../logging.dart';
import '../prefs_reader.dart';
import '../settings/persist.dart';
import '../settings/store.dart';

/// What the user answered when the app asked to report what fails.
///
/// Nothing is reported until there is an answer -
/// [ADR 0013 §1](../../../docs/adr/0013-observability-with-sentry.md). One key
/// carries all three states: absent is a question nobody has answered,
/// which sends nothing and is asked at the next launch, and the two values are
/// the two buttons. Settings → Diagnostics moves the same key.
///
/// It replaced `diagnostics.share_logs` and `diagnostics.notice_shown`, which
/// are left on the disk unread. An answer given under those was given to a
/// notice that said sharing was already on, so it is asked again - once, of
/// everybody, whatever it was. The recording has a new key for the same
/// reason: `diagnostics.share_replay` can hold a yes from that time, and only
/// one given to this question may start a recording. A no in it still counts:
/// see [offerReplay].
///
/// Constructed rather than a `static final instance`, unlike the three
/// preference stores it is a sibling of. Those are the legacy shape CLAUDE.md
/// names, and this is read by `Telemetry`, the window that asks and the
/// settings screen, so passing it is cheap here where retrofitting the other
/// three would be a task of its own.
class DiagnosticsSettings extends PrefsBackedSettings {
  static const String _consentKey = 'diagnostics.consent';
  static const String _replayKey = 'diagnostics.record_screen';

  /// The recording's key up to 0.19.0. Read, never written.
  static const String _oldReplayKey = 'diagnostics.share_replay';

  /// Whether replay can record on this platform at all.
  ///
  /// `ReplayIntegration` gates on `supportsReplay` - `@internal`, with no
  /// public accessor anywhere in `sentry_flutter`, so this mirrors it by hand
  /// (checked again at 10.10.0). It is true only in the Java binding and, for
  /// Cocoa, only on iOS - so the four desktop targets record nothing whatever
  /// the rates say, and neither does web without the experimental
  /// `enableWebReplay`, which this app does not set. The same shape as
  /// `HomeWidgetService.supported` and `PushService.isSupported`, and here
  /// rather than in `Telemetry` because the Diagnostics screen needs it too
  /// and already holds this object.
  ///
  /// Read by the screen and the window, to leave the row out instead of
  /// offering a switch that does nothing; by [answer], to store no choice about
  /// a recording; and by [shareReplay], which is what `Telemetry._reconcile`
  /// goes by and so never tears the SDK down for a rate nothing will read.
  /// [defaultTargetPlatform] and not `Platform.isAndroid`, which is what the
  /// rest of the app reaches for: a widget test runs on the host, so `dart:io`
  /// would answer Windows and hide the row from the tests that cover it. This
  /// one is overridable through `debugDefaultTargetPlatformOverride`, which is
  /// how `diagnostics_screen_test.dart` pins a phone. It is also the right
  /// answer on web, where `Platform` throws.
  ///
  /// **Not below iOS 17**, though the recorder runs there. The recording holds
  /// every touch the app is handed, and until 17 the system's keyboard was
  /// part of the app that called it up: whatever was typed, a key or a
  /// password, can be read back from where the letters are. From 17 on, and on
  /// Android, the keyboard is a process of its own and keeps its touches.
  static bool get replaySupported =>
      !kIsWeb &&
      switch (defaultTargetPlatform) {
        TargetPlatform.android => true,
        TargetPlatform.iOS => switch (debugIosVersion ??
            (Platform.isIOS ? Platform.operatingSystemVersion : null)) {
          final version? => _keyboardIsApart(version),
          null => true,
        },
        _ => false,
      };

  /// What [replaySupported] takes the phone's iOS for, where a test is not run
  /// on one.
  @visibleForTesting
  static String? debugIosVersion;

  /// Whether the iOS that calls itself [version] - "Version 17.2 (Build
  /// 21C62)", in the phone's language - runs its keyboard outside the app.
  /// No, when there is no number to go by.
  static bool _keyboardIsApart(String version) {
    final major = RegExp(r'\d+').firstMatch(version)?[0];
    return major != null && int.parse(major) >= 17;
  }

  bool? _consent;
  bool _shareReplay = false;
  bool _offerReplay = false;

  /// The answer, or null while there is none.
  ///
  /// Null is what makes the notice due, and it is not a "no": the difference
  /// is only whether the question is asked again.
  bool? get consent => _consent;

  /// Whether anything may be sent. False without an answer.
  bool get shareLogs => _consent ?? false;

  /// Whether the screen is recorded, for a replay to go with a failure.
  ///
  /// Subordinate to [shareLogs] rather than independent of it: with sharing
  /// off the SDK is not running, so nothing is recorded and there is nothing
  /// for a recording to be attached to. The Diagnostics screen leaves this row
  /// out in that state rather than showing a control that does nothing.
  ///
  /// **False when nothing is stored**, for the same reason [shareLogs] is. A
  /// recording is only *sent* once something has failed, but it is *made*
  /// the whole time the app is open: `onErrorSampleRate` above zero starts the
  /// native recorder at init and the frames go into a rolling buffer. So it
  /// needs an answer of its own, and [answer] stores one either way.
  ///
  /// False too where [replaySupported] is, whatever is stored: a yes can have
  /// been given by a version that did record there.
  bool get shareReplay => replaySupported && shareLogs && _shareReplay;

  /// Where the recording's switch starts in the window that asks.
  ///
  /// On, except for somebody who had turned the recording off in Settings
  /// before there was a window: asking everybody once more must not undo that.
  /// The old key says so. It was written only when that switch was moved, and
  /// a yes in it changes nothing, because on is where the switch starts.
  ///
  /// Off too where the store did not open: the no may be in there.
  bool get offerReplay => _offerReplay;

  /// Whether the last [consent] given did not reach the disk, so that the next
  /// launch goes by what was there before: the question again, or the old
  /// answer.
  ///
  /// `Telemetry.start` reports it. The store's own line about a refused write
  /// is said before the yes has brought up anything to send it.
  bool get answerLost => _answerLost;
  bool _answerLost = false;

  @override
  void readFrom(PrefsReader reader) {
    final consent = reader.orNull<bool>(_consentKey);
    final shareReplay = reader.or(_replayKey, false);
    _offerReplay = reader.or(_oldReplayKey, true);
    reader.report('[Diagnostics]');

    // An answer that beat the read keeps. A store that would not open at
    // launch leaves the read free to be tried again, and once the window is up
    // the next to try it is `Telemetry.start`, from inside the notification
    // that **Allow** was tapped - before the answer has reached the disk.
    // Reading then would put the question back over the answer.
    if (chosen) return;
    _consent = consent;
    _shareReplay = shareReplay;
  }

  /// Leaves the question unanswered, so nothing is sent.
  ///
  /// There is no answer to fall back on, and acting without one is what
  /// [consent] exists to prevent. The cost is a user whose preference file is
  /// broken for good, who is asked at every launch.
  @override
  void onLoadFailed(Object error, StackTrace stack) {
    final then = chosen
        ? 'going by the answer given in this run'
        : 'nothing is reported until it is answered';
    LogService.warn(
      '[Diagnostics] load failed, $then: '
      '${LogService.describe(error, stack)}',
    );
  }

  @override
  void resetFields() {
    _consent = null;
    _shareReplay = false;
    _offerReplay = false;
    _answerLost = false;
  }

  /// Records what was tapped in the notice, both halves of it at once.
  ///
  /// One call and one notification, because `Telemetry` starts from the
  /// notification: told of the consent first and of the recording second, it
  /// would bring the SDK up without the recorder and restart it at once.
  ///
  /// The recording is stored before the consent for the same reason at the
  /// next launch. A process that dies between the two, or a store that takes
  /// neither, is a question still unanswered rather than a yes with half of it
  /// missing. A no is whole without the recording, so it is stored even where
  /// that was refused.
  ///
  /// Refusing stores the recording as off too, whatever its switch said.
  /// Turning sharing on later, in Settings, is then turning on what that
  /// switch says and not a recording as well.
  Future<void> answer({required bool allow, required bool replay}) async {
    _consent = allow;
    if (replaySupported) _shareReplay = allow && replay;
    _answerLost = false;
    markChosen();
    notifyListeners();
    final recordingStored =
        !replaySupported || await _persistReplay(allow && replay);
    if (allow && !recordingStored) {
      _answerLost = true;
      return;
    }
    // Unless Settings has moved it while the recording was being written: that
    // is the later answer, and it is already on the disk.
    if (_consent == allow) await _persistConsent(allow);
  }

  /// Applies the Settings switch to this object and persists it, in that order.
  ///
  /// The same key [answer] writes, so moving the switch is an answer: a user
  /// who gets there before the notice does is not asked.
  ///
  /// Listeners fire before the write lands, which is deliberate and is what
  /// `persistSetting` exists for: the switch stays where the user put it and
  /// `Telemetry` starts or stops from the listener, whether or not the disk
  /// agreed. Returns whether it did, because off is the one setting whose
  /// refused write matters to the user: a stored yes is still there, and the
  /// next launch acts on it.
  ///
  /// Starting and stopping the SDK is **not** done here. `Telemetry` listens,
  /// so the dependency runs one way - telemetry knows about the switch, the
  /// switch knows nothing about Sentry - and so this stays testable without
  /// the SDK.
  Future<bool> setShareLogs(bool value) async {
    if (value == _consent) return true;
    _consent = value;
    _answerLost = false;
    markChosen();
    notifyListeners();
    return _persistConsent(value);
  }

  /// Applies the replay choice to this object and persists it.
  ///
  /// The same shape as [setShareLogs], and for the same reason - but what
  /// `Telemetry` does with the notification differs: the SDK reads a replay
  /// sample rate once, at `init`, so it is changed by bringing the SDK down and
  /// up again. `Telemetry._reconcile` owns that;
  /// this still knows nothing about Sentry.
  Future<bool> setShareReplay(bool value) async {
    if (value == _shareReplay) return true;
    _shareReplay = value;
    notifyListeners();
    return _persistReplay(value);
  }

  Future<bool> _persistConsent(bool value) async {
    final stored = await persistSetting(
      'share logs with developers',
      (prefs) => prefs.setBool(_consentKey, value),
    );
    _answerLost = !stored;
    return stored;
  }

  Future<bool> _persistReplay(bool value) => persistSetting(
    'send a replay with a failure',
    (prefs) => prefs.setBool(_replayKey, value),
  );
}
