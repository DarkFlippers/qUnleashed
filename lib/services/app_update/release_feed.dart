import 'dart:convert';

import '../http/app_http.dart';
import 'app_version.dart';

/// Which published releases the app offers to update to.
enum AppUpdateChannel {
  /// Tagged releases only.
  stable,

  /// The rolling `dev` prerelease too, or the latest release when that is
  /// newer - which it is between a release and the next push to `main`.
  dev;

  /// The stored name back; null for anything this build does not know.
  static AppUpdateChannel? parse(String? raw) =>
      raw == null ? null : values.asNameMap()[raw];
}

/// The two releases a channel is read from.
enum ReleaseTrack {
  /// The release GitHub marks as latest - the newest tagged one.
  stable,

  /// The rolling prerelease every push to `main` replaces, tagged `dev`.
  dev,
}

/// What the Windows build of one release carries.
enum WindowsAssetKind {
  /// `qunleashed_<version>_windows_x64_setup.exe`, the installer.
  setup,

  /// `qunleashed_<version>_windows_x64.exe`, the self-extracting copy that
  /// runs without installing.
  portable,
}

/// One Windows file of a release, with the checksum its `SHA256SUMS` gives.
///
/// Made only by [tryParse], so [version] and [kind] are always the ones
/// [name] spells and [sha256] is always lower case - the installer compares
/// it with a computed digest as plain text.
class ReleaseAsset {
  const ReleaseAsset._({
    required this.name,
    required this.sha256,
    required this.version,
    required this.kind,
  });

  final String name;

  /// Lower-case hex.
  final String sha256;
  final AppVersion version;
  final WindowsAssetKind kind;

  static final RegExp _name = RegExp(
    r'^qunleashed_(\d+\.\d+\.\d+(?:-dev\.\d+)?)_windows_x64(_setup)?\.exe$',
  );

  /// The asset [name] describes, or null when it is not a Windows build of
  /// the app - the APKs, the macOS image, the raw ZIP.
  static ReleaseAsset? tryParse(String name, String sha256) {
    final match = _name.firstMatch(name);
    if (match == null) return null;
    final version = AppVersion.tryParse(match.group(1)!);
    if (version == null) return null;
    return ReleaseAsset._(
      name: name,
      sha256: sha256.toLowerCase(),
      version: version,
      kind: match.group(2) == null
          ? WindowsAssetKind.portable
          : WindowsAssetKind.setup,
    );
  }
}

/// A release's `SHA256SUMS`, read for its Windows files.
///
/// Read line by line and tolerantly, per ADR 0005: a line that is not a
/// checksum and a file name is counted in [skipped] rather than failing the
/// whole read, and a release without Windows files is a release with nothing
/// to offer rather than an error.
///
/// `SHA256SUMS` rather than the GitHub API because it is a release asset with
/// a fixed name, so `releases/latest/download/SHA256SUMS` reaches it without
/// the API - which allows 60 unauthenticated requests an hour per address, and
/// a shared office or mobile address runs that out for everyone behind it. It
/// also carries the version (in the file names) and the checksum the download
/// is verified against, so nothing else has to be fetched.
class ReleaseManifest {
  const ReleaseManifest._({this.setup, this.portable, this.skipped = const []});

  final ReleaseAsset? setup;
  final ReleaseAsset? portable;

  /// The lines that could not be read, for a log line that names them.
  final List<String> skipped;

  /// The version this release carries on Windows, or null with no Windows
  /// files at all.
  AppVersion? get version => (setup ?? portable)?.version;

  // `sha256sum -b` writes `<hash> *<name>`; the text mode `<hash>  <name>` is
  // accepted too, so a by-hand regeneration still reads.
  static final RegExp _line = RegExp(r'^([0-9a-fA-F]{64}) [ *](\S.*)$');

  static ReleaseManifest parse(String text) {
    ReleaseAsset? setup;
    ReleaseAsset? portable;
    final skipped = <String>[];
    for (final raw in const LineSplitter().convert(text)) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      final match = _line.firstMatch(line);
      if (match == null) {
        skipped.add(line);
        continue;
      }
      final asset = ReleaseAsset.tryParse(match.group(2)!, match.group(1)!);
      if (asset == null) continue;
      switch (asset.kind) {
        case WindowsAssetKind.setup:
          setup ??= asset;
        case WindowsAssetKind.portable:
          portable ??= asset;
      }
    }
    // Both come from one build job, so they always agree. If they ever do
    // not, the installer is the one an update runs, so its version is the
    // release's, and the portable line that disagrees is named in [skipped]
    // so the mismatch reaches the log.
    if (setup != null &&
        portable != null &&
        portable.version != setup.version) {
      skipped.add(portable.name);
      portable = null;
    }
    return ReleaseManifest._(
      setup: setup,
      portable: portable,
      skipped: skipped,
    );
  }
}

/// A published release the app could move to.
class ReleaseCandidate {
  ReleaseCandidate({
    required this.track,
    required this.version,
    required this.setup,
  }) : assert(
         setup == null ||
             (setup.kind == WindowsAssetKind.setup && setup.version == version),
       );

  final ReleaseTrack track;
  final AppVersion version;

  /// The installer, which an installed copy runs to update itself. Absent from
  /// every release made before the installer existed.
  final ReleaseAsset? setup;

  /// Where the release is described, for a copy that cannot update itself.
  Uri get pageUrl => switch (track) {
    ReleaseTrack.stable => Uri.parse('${ReleaseFeed.releasesUrl}/latest'),
    ReleaseTrack.dev => Uri.parse('${ReleaseFeed.releasesUrl}/tag/dev'),
  };

  /// Where [asset] downloads from.
  ///
  /// Through the track rather than the tag, so this never has to know how a
  /// release is tagged. A release replaced between the check and the
  /// download makes this a 404, which the installer reports as
  /// [ReleaseGoneException].
  Uri downloadUrl(ReleaseAsset asset) =>
      Uri.parse('${ReleaseFeed.downloadBase(track)}/${asset.name}');
}

/// A file the feed named is not there: its release was replaced - the `dev`
/// one is, on every push to `main` - or a newer release took `latest` between
/// the check and the download, or the release lists a file whose upload has
/// not finished or never did.
///
/// What a 404 on a file the feed named becomes, so a caller tests a type and
/// not a status code. What it means stays with the caller: [ReleaseFeed.read]
/// takes it as "no dev release" on the `dev` track and a failure on the
/// stable one, and `AppUpdateController.install` checks again.
class ReleaseGoneException implements Exception {
  ReleaseGoneException(this.track, this.url);

  final ReleaseTrack track;
  final String url;

  /// [error] as one of these when it is a 404 from [track]'s release, or null
  /// when it is anything else.
  static ReleaseGoneException? of(Object error, ReleaseTrack track) =>
      error is AppHttpException && error.statusCode == 404
      ? ReleaseGoneException(track, error.url)
      : null;

  @override
  String toString() => 'ReleaseGoneException: ${track.name}: $url is a 404';
}

/// Fetches a URL's body as text. Throws [AppHttpException] on a status other
/// than 2xx.
typedef FetchText = Future<String> Function(Uri uri);

/// What a read of the feed found: the release on offer, if any, and what went
/// wrong on the way without stopping it, one sentence each, for the log.
typedef ReleaseRead = ({ReleaseCandidate? candidate, List<String> problems});

/// Reads the published releases.
class ReleaseFeed {
  ReleaseFeed({FetchText? fetchText}) : _fetchText = fetchText ?? _fetch;

  static const String releasesUrl =
      'https://github.com/DarkFlippers/qUnleashed/releases';

  final FetchText _fetchText;

  /// Where [track]'s files download from, without the file name.
  static String downloadBase(ReleaseTrack track) => switch (track) {
    ReleaseTrack.stable => '$releasesUrl/latest/download',
    ReleaseTrack.dev => '$releasesUrl/download/dev',
  };

  /// Where [track]'s `SHA256SUMS` is.
  static Uri manifestUrl(ReleaseTrack track) =>
      Uri.parse('${downloadBase(track)}/SHA256SUMS');

  static Future<String> _fetch(Uri uri) async =>
      utf8.decode(await AppHttp.getBytes(uri), allowMalformed: true);

  /// What [track] offers on Windows, or null when it has no Windows files.
  ///
  /// A 404 on the `dev` track is "no dev release right now", noted in
  /// [ReleaseRead.problems] rather than thrown: that prerelease is deleted and
  /// published again on every push to `main`, so there is none while the
  /// release job uploads, and none at all after a job that failed between the
  /// two. `releases/latest` always exists, so a 404 there means the latest
  /// release has no `SHA256SUMS` - a release made by hand - and throws like any
  /// other failure.
  Future<ReleaseRead> read(ReleaseTrack track) async {
    final String text;
    try {
      text = await _fetchText(manifestUrl(track));
    } catch (e) {
      final gone = ReleaseGoneException.of(e, track);
      if (gone == null || track != ReleaseTrack.dev) rethrow;
      return (candidate: null, problems: ['no dev release: ${gone.url}']);
    }
    final manifest = ReleaseManifest.parse(text);
    final version = manifest.version;
    return (
      candidate: version == null
          ? null
          : ReleaseCandidate(
              track: track,
              version: version,
              setup: manifest.setup,
            ),
      problems: [
        for (final line in manifest.skipped) '${track.name}: skipped "$line"',
      ],
    );
  }

  /// The newest release [channel] offers, read from every track it covers.
  ///
  /// One track failing does not hide the other: Development still offers a
  /// dev build while the latest release cannot be read, and the failure is
  /// one of the [ReleaseRead.problems]. Throws only when every track failed.
  Future<ReleaseRead> newest(AppUpdateChannel channel) async {
    final tracks = switch (channel) {
      AppUpdateChannel.stable => const [ReleaseTrack.stable],
      AppUpdateChannel.dev => const [ReleaseTrack.stable, ReleaseTrack.dev],
    };
    final outcomes = await Future.wait([
      for (final track in tracks) _settle(track),
    ]);
    if (outcomes.every((o) => o.read == null)) {
      final first = outcomes.first;
      Error.throwWithStackTrace(first.error!, first.stack!);
    }
    ReleaseCandidate? best;
    final problems = <String>[];
    for (final o in outcomes) {
      final read = o.read;
      if (read == null) {
        problems.add('${o.track.name}: ${o.error}');
        continue;
      }
      problems.addAll(read.problems);
      final c = read.candidate;
      if (c != null && (best == null || c.version > best.version)) best = c;
    }
    return (candidate: best, problems: problems);
  }

  Future<
    ({ReleaseTrack track, ReleaseRead? read, Object? error, StackTrace? stack})
  >
  _settle(ReleaseTrack track) async {
    try {
      return (track: track, read: await read(track), error: null, stack: null);
    } catch (e, st) {
      return (track: track, read: null, error: e, stack: st);
    }
  }
}
