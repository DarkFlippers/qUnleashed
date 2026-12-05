import '../build_identity.dart';

/// A version as the release assets spell it, ordered the way builds are made.
///
/// A release is `0.18.2`; a dev build is `0.18.2-dev.109780`, the cycle's
/// version plus the build number (`derive_version.sh` writes that asset
/// version, ADR 0014 §2 and §6). Every dev build in a cycle shares the version,
/// so the number is what orders them.
///
/// A dev build comes *before* the release of the same version: it is a build
/// toward it. That ordering is only safe because CI refuses a dev build of a
/// version that is already released (`derive_version.sh`'s published-version
/// guard) - so there is never a `0.18.2-dev.N` made after `0.18.2` that this
/// would wrongly rank below it.
class AppVersion implements Comparable<AppVersion> {
  const AppVersion(this.major, this.minor, this.patch, {this.devBuild});

  final int major;
  final int minor;
  final int patch;

  /// The build number of a dev build, or null for a release.
  final int? devBuild;

  bool get isDev => devBuild != null;

  static final RegExp _pattern = RegExp(
    r'^(\d+)\.(\d+)\.(\d+)(?:-dev\.(\d+))?$',
  );

  /// `0.18.2` or `0.18.2-dev.109780`; null for anything else.
  static AppVersion? tryParse(String text) {
    final match = _pattern.firstMatch(text.trim());
    if (match == null) return null;
    // tryParse, because a run of digits too long for an int is still a match
    // and `int.parse` would throw on it rather than return nothing.
    final major = int.tryParse(match.group(1)!);
    final minor = int.tryParse(match.group(2)!);
    final patch = int.tryParse(match.group(3)!);
    final devText = match.group(4);
    final dev = devText == null ? null : int.tryParse(devText);
    if (major == null || minor == null || patch == null) return null;
    if (devText != null && dev == null) return null;
    return AppVersion(major, minor, patch, devBuild: dev);
  }

  /// The running build, or null when it has nothing to compare.
  ///
  /// Null for a `local` build - a tree nobody else has, which no published
  /// build is newer or older than in any sense worth acting on - and for a
  /// version the platform would not report, and for a dev build with no
  /// build number: CI always stamps one, and a made-up number would be
  /// compared and shown as if it were real (ADR 0009).
  static AppVersion? ofBuild(BuildStamp stamp) {
    final release = switch (stamp.channel) {
      BuildChannel.local => null,
      BuildChannel.dev || BuildChannel.release => tryParse(stamp.version),
    };
    // A version that already carries a suffix is not one package_info hands
    // back; refusing it keeps a malformed define from reading as a dev build.
    if (release == null || release.isDev) return null;
    if (stamp.channel == BuildChannel.release) return release;
    final build = int.tryParse(stamp.build);
    if (build == null) return null;
    return AppVersion(
      release.major,
      release.minor,
      release.patch,
      devBuild: build,
    );
  }

  @override
  int compareTo(AppVersion other) {
    for (final (a, b) in [
      (major, other.major),
      (minor, other.minor),
      (patch, other.patch),
    ]) {
      if (a != b) return a.compareTo(b);
    }
    final mine = devBuild;
    final theirs = other.devBuild;
    if (mine == null && theirs == null) return 0;
    // The release outranks every dev build toward it.
    if (mine == null) return 1;
    if (theirs == null) return -1;
    return mine.compareTo(theirs);
  }

  bool operator >(AppVersion other) => compareTo(other) > 0;

  @override
  bool operator ==(Object other) =>
      other is AppVersion && compareTo(other) == 0;

  @override
  int get hashCode => Object.hash(major, minor, patch, devBuild);

  /// The asset spelling: `0.18.2` or `0.18.2-dev.109780`.
  @override
  String toString() {
    final name = '$major.$minor.$patch';
    return isDev ? '$name-dev.$devBuild' : name;
  }

  /// How the app shows a version elsewhere: `0.18.2`, or `0.18.2-dev · 109780`
  /// in the shape of the build line at the foot of the Tools screen.
  String get label {
    final name = '$major.$minor.$patch';
    return isDev ? '$name-dev · $devBuild' : name;
  }
}
