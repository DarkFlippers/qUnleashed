// What a build decides about reporting, before anything is sent.
//
// Its own file because it is the half of `Telemetry` that needs **nothing**:
// no DSN, no platform channel, no SDK. `test/telemetry_test.dart` exercises it
// directly, and keeping it here makes that property visible rather than
// asserted in a doc comment.
import '../build_identity.dart';

/// What a build would tell Sentry about itself, decided before anything is
/// sent.
///
/// A value rather than a block inside [Telemetry.start], so every rule in it
/// can be checked without a DSN, a platform channel or an SDK -
/// [0002](../../../docs/adr/0002-dependencies-are-passed-in.md). The reasons
/// reporting does not happen are the interesting part, and all three are
/// decided here: no DSN compiled in, a user who has not answered yet, and one
/// who said no.
class TelemetryPlan {
  TelemetryPlan({
    required this.dsn,
    required this.consent,
    required this.shareReplay,
    required BuildStamp stamp,
    this.nativeDatabasePath,
  }) : release = stamp.sentryRelease,
       dist = stamp.build.isEmpty ? null : stamp.build,
       environment = stamp.channel.name,
       version = stamp.version,
       commit = stamp.commit,
       flipperlibCommit = stamp.flipperlibCommit,
       dartufbtCommit = stamp.dartufbtCommit;

  /// Public by design: a DSN identifies a project and authorises nothing but
  /// writing to it, which is why it ships inside the binary rather than coming
  /// from a secret store. `SENTRY_AUTH_TOKEN` is the one that must never be
  /// compiled in — see `docs/releasing.md`.
  final String dsn;

  /// What the user answered, or null while there is no answer.
  /// `DiagnosticsSettings.consent`.
  final bool? consent;

  /// Whether this build records a replay for an error, §1's second switch.
  ///
  /// Not part of [why]: replay off is not a reason to send nothing, it is one
  /// signal fewer. `DiagnosticsSettings.shareReplay` is never true without a
  /// yes to [consent].
  final bool shareReplay;

  /// 0014 §5, with `unknown` where the version goes when the platform would not
  /// say it.
  final String release;

  /// The build number, or **null** when the platform would not say.
  ///
  /// Nullable for the reason [tags] gives about an empty tag: `SentryOptions`
  /// takes `String?` here, so unset and empty are different on the wire, and
  /// `dist: ""` would group every report from an affected build under a
  /// distribution named empty string. ADR 0009.
  final String? dist;

  final String environment;

  /// The version with no channel or build number in it, `0.20.1`, or empty
  /// when the platform would not say.
  final String version;

  final String commit;
  final String flipperlibCommit;
  final String dartufbtCommit;

  /// Where the native SDK keeps undelivered crashes, or null for its own
  /// default. `Telemetry._nativeDatabasePath` has why that default is wrong
  /// here.
  final String? nativeDatabasePath;

  /// Why nothing is being sent, or null when something is.
  ///
  /// None of the reasons is a fault. Every local build has no DSN unless the
  /// developer passed one, a first launch has no answer, and the switch being
  /// off is the user's. None is reported as a failure: the one line in the log
  /// is for someone wondering why a build they expected to report is silent.
  String? get why {
    if (dsn.isEmpty) return 'no DSN was compiled in';
    return switch (consent) {
      null => 'the user has not answered yet',
      false => 'sharing is off in Settings',
      true => null,
    };
  }

  /// The tags 0014 §3 asks for, minus the ones nothing can fill.
  ///
  /// `version` is here although [release] holds it too: a chart cannot group
  /// by a part of a release name, and that name is different for every build.
  /// The tag is the same for a release and for every build made toward it, and
  /// [environment] tells those apart (#753).
  ///
  /// An empty value is left out rather than sent as `''`. A tag present and
  /// blank reads, in a filter, as a build that was asked and had nothing to
  /// say, which is indistinguishable from a bug in the define — and the
  /// submodule tags are legitimately absent in a build made outside CI.
  Map<String, String> get tags => {
    if (version.isNotEmpty) 'version': version,
    if (commit.isNotEmpty) 'commit': commit,
    if (flipperlibCommit.isNotEmpty) 'flipperlib': flipperlibCommit,
    if (dartufbtCommit.isNotEmpty) 'dartufbt': dartufbtCommit,
  };
}
