// The ID that names a Windows or Linux install in reports - #698.
//
// Its own file because it is the one place the app reads something
// sentry-native keeps for itself, and the format it depends on should be
// found next to the reason it is read at all.
import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;

import '../logging.dart';

/// Whether reports from this platform need [readNativeInstallId] put on them
/// as the user.
///
/// On Android, iOS and macOS every event already carries the native SDK's
/// installation ID: sentry_flutter's `LoadContextsIntegration` copies the
/// native scope's user onto any event that has none, and on those three that
/// user always has an ID - sentry-android's `serializeScope` fills in its own,
/// and sentry_flutter's Swift plugin fills in sentry-cocoa's.
///
/// On Windows and Linux the native SDK is sentry-native, whose binding answers
/// `supportsLoadContexts => false`, so that integration is never added and
/// nothing the Dart side sends - errors, transactions, logs - carries a user.
/// sentry-native does have an installation ID: it fills it in as its own crash
/// reports' `user.id` (its global scope starts with an empty user, and a user
/// with no `id` gets this one) and uses it as every session's distinct ID.
/// Nothing the Dart side sent carried it; ADR 0013 §6.1 has what that did to
/// the user counts.
///
/// **Only these two.** A user set from Dart wins over the native one -
/// `LoadContextsIntegration` fills `event.user` only when it is empty - so
/// setting one on Android, iOS or macOS would replace the ID every report from
/// those has carried.
///
/// Mirrors sentry_flutter by hand, the way
/// `DiagnosticsSettings.replaySupported` does and for the same reason: the
/// binding is `@internal`. Checked again at 10.10.0, whose C binding still
/// loads no contexts. [defaultTargetPlatform] so a test can set it with
/// `debugDefaultTargetPlatformOverride`.
bool get installIdNeeded =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.linux);

/// sentry-native's own database folder when it is given none: `.sentry-native`
/// in the working directory (`sentry_options.c` in 0.16.6 and 0.17.8).
const String _nativeDefaultDatabase = '.sentry-native';

/// The installation ID sentry-native keeps in [databasePath], or null when it
/// cannot be read. **Never throws.**
///
/// Read after the SDK is up, because sentry-native's init is what makes the
/// file - and waited for, up to [patience], because on Windows that init runs
/// on a worker 10 does not wait for (`sentry_native_worker.dart`, since
/// 10.6.0), so a first launch can get here before the file exists. Linux inits
/// on the calling isolate and finds it at once, as does every later launch.
/// `sentry__run_load_installation_id` keeps a UUIDv4 on line 1 and the
/// DSN's public key on line 2, and writes a new UUID when the key differs.
/// Line 2 is not checked here, so this trusts that rewrite to have landed. The
/// format is documented in sentry-native's own `sentry_database.h` but is not
/// a public API, so this checks the file starts with a UUID rather than
/// trusting it.
///
/// The same value rather than an ID of the app's own, because sentry-native
/// already sends this one: on its crash reports as `user.id`, and on every
/// session as the distinct ID. `sentry_set_user` with any other would replace
/// both from then on and count each install twice. With this one neither
/// changes.
///
/// [databasePath] is what the SDK was given, so null means it used its own
/// default, and that is read instead. Not quite always: when that folder is
/// not writable, 10 picks one under `%LOCALAPPDATA%` or the XDG cache, which
/// this does not follow, and the read ends at `caught`. The app passes a path
/// unless `path_provider` failed, so that takes both at once.
///
/// A file that is missing or is not in this shape is logged at `caught`: what
/// the Dart side sends still goes, without a user, as it did before. Once per
/// start, which is a launch or a turn of the switch.
Future<String?> readNativeInstallId(
  String? databasePath, {
  Duration patience = const Duration(seconds: 5),
}) async {
  final folder = databasePath ?? _nativeDefaultDatabase;
  final file = File('$folder/installation_id');
  final deadline = DateTime.now().add(patience);
  while (!await file.exists() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  String reason;
  try {
    final text = await file.readAsString();
    final id = _uuid.matchAsPrefix(text)?[0];
    if (id != null) return id;
    reason = 'the file does not start with a UUID';
  } catch (e, st) {
    reason = LogService.describe(e, st);
  }
  LogService.caught(
    '[Telemetry] no sentry-native install id, reports go without a user: '
    '$reason',
  );
  return null;
}

/// sentry-native's `sentry_uuid_as_string`: lower-case hex, hyphenated. Matched
/// as a prefix, because line 2 follows it.
final RegExp _uuid = RegExp(
  r'[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}',
);
