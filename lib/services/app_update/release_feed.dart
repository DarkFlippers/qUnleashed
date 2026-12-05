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
class ReleaseAsset {
  const ReleaseAsset({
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
    return ReleaseAsset(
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
  const ReleaseManifest({this.setup, this.portable, this.skipped = const []});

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
    // not, the installer is the one an update runs, so its version is the one
    // this release is taken to be - and the portable file is set aside rather
    // than offered under a version it does not carry.
    if (setup != null &&
        portable != null &&
        portable.version != setup.version) {
      skipped.add(portable.name);
      portable = null;
    }
    return ReleaseManifest(setup: setup, portable: portable, skipped: skipped);
  }
}

/// A published release the app could move to.
class ReleaseCandidate {
  const ReleaseCandidate({
    required this.track,
    required this.version,
    required this.setup,
    required this.portable,
  });

  final ReleaseTrack track;
  final AppVersion version;

  /// The installer, which an installed copy runs to update itself. Absent from
  /// every release made before the installer existed.
  final ReleaseAsset? setup;

  /// The self-extracting copy, for a portable copy to download by hand.
  final ReleaseAsset? portable;

  /// Where the release is described, for a copy that cannot update itself.
  Uri get pageUrl => switch (track) {
    ReleaseTrack.stable => Uri.parse('${ReleaseFeed.releasesUrl}/latest'),
    ReleaseTrack.dev => Uri.parse('${ReleaseFeed.releasesUrl}/tag/dev'),
  };

  /// Where [asset] downloads from.
  ///
  /// Through the track rather than the tag, so this never has to know how a
  /// release is tagged. A release published between the check and the
  /// download makes this a 404, which reads as a failed download and is
  /// answered by checking again.
  Uri downloadUrl(ReleaseAsset asset) => switch (track) {
    ReleaseTrack.stable => Uri.parse(
      '${ReleaseFeed.releasesUrl}/latest/download/${asset.name}',
    ),
    ReleaseTrack.dev => Uri.parse(
      '${ReleaseFeed.releasesUrl}/download/dev/${asset.name}',
    ),
  };
}

/// Fetches a URL's body as text. Throws [AppHttpException] on a status other
/// than 2xx.
typedef FetchText = Future<String> Function(Uri uri);

/// Reads the published releases.
class ReleaseFeed {
  ReleaseFeed({FetchText? fetchText}) : _fetchText = fetchText ?? _fetch;

  static const String repository = 'DarkFlippers/qUnleashed';
  static const String releasesUrl = 'https://github.com/$repository/releases';

  final FetchText _fetchText;

  /// Where [track]'s `SHA256SUMS` is.
  static Uri manifestUrl(ReleaseTrack track) => switch (track) {
    ReleaseTrack.stable => Uri.parse('$releasesUrl/latest/download/SHA256SUMS'),
    ReleaseTrack.dev => Uri.parse('$releasesUrl/download/dev/SHA256SUMS'),
  };

  static Future<String> _fetch(Uri uri) async =>
      utf8.decode(await AppHttp.getBytes(uri), allowMalformed: true);

  /// What [track] offers on Windows, or null when it has no release or no
  /// Windows files.
  ///
  /// A 404 is "no such release", not a failure: the `dev` prerelease is
  /// deleted and published again on every push to `main`, so for a few
  /// seconds in each build there is none. Any other failure throws.
  Future<({ReleaseCandidate? candidate, List<String> skipped})> read(
    ReleaseTrack track,
  ) async {
    final String text;
    try {
      text = await _fetchText(manifestUrl(track));
    } on AppHttpException catch (e) {
      if (e.statusCode == 404) return (candidate: null, skipped: <String>[]);
      rethrow;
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
              portable: manifest.portable,
            ),
      skipped: manifest.skipped,
    );
  }

  /// The newest release [channel] offers, read from both tracks it covers.
  Future<({ReleaseCandidate? candidate, List<String> skipped})> newest(
    AppUpdateChannel channel,
  ) async {
    final tracks = switch (channel) {
      AppUpdateChannel.stable => const [ReleaseTrack.stable],
      AppUpdateChannel.dev => const [ReleaseTrack.stable, ReleaseTrack.dev],
    };
    final reads = await Future.wait(tracks.map(read));
    ReleaseCandidate? best;
    for (final r in reads) {
      final c = r.candidate;
      if (c != null && (best == null || c.version > best.version)) best = c;
    }
    return (candidate: best, skipped: [for (final r in reads) ...r.skipped]);
  }
}
