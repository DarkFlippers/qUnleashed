import 'dart:convert';

import 'package:crypto/crypto.dart';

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

/// A release's one Windows download, `qunleashed_<version>_windows_x64.exe`,
/// with the checksum its `SHA256SUMS` gives.
///
/// The same file is what a user downloads and what an installed copy runs to
/// update itself: it carries the setup, and the app's window that runs it.
///
/// Made only by [tryParse], so [version] is always the one [name] spells and
/// [sha256] is always lower case - the installer compares it with a computed
/// digest as plain text.
class ReleaseAsset {
  const ReleaseAsset._({
    required this.name,
    required this.sha256,
    required this.version,
  });

  final String name;

  /// Lower-case hex.
  final String sha256;
  final AppVersion version;

  static final RegExp _name = RegExp(
    r'^qunleashed_(\d+\.\d+\.\d+(?:-dev\.\d+)?)_windows_x64\.exe$',
  );

  /// The asset [name] describes, or null when it is not the Windows download
  /// - another platform's file, or a Windows one under any other name.
  static ReleaseAsset? tryParse(String name, String sha256) {
    final match = _name.firstMatch(name);
    if (match == null) return null;
    final version = AppVersion.tryParse(match.group(1)!);
    if (version == null) return null;
    return ReleaseAsset._(
      name: name,
      sha256: sha256.toLowerCase(),
      version: version,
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
/// is verified against, so nothing else has to be fetched for the check - and
/// whether the release has notes, and the checksum they are verified against.
class ReleaseManifest {
  const ReleaseManifest._({
    this.download,
    this.notesSha256,
    this.skipped = const [],
  });

  /// The release's Windows download, or null when it lists none.
  final ReleaseAsset? download;

  /// The digest of the release's [ReleaseFeed.notesName], lower-case hex, or
  /// null when it lists none - every release published before the app read
  /// notes.
  final String? notesSha256;

  /// The lines that could not be read, for a log line that names them.
  final List<String> skipped;

  // `sha256sum -b` writes `<hash> *<name>`; the text mode `<hash>  <name>` is
  // accepted too, so a by-hand regeneration still reads.
  static final RegExp _line = RegExp(r'^([0-9a-fA-F]{64}) [ *](\S.*)$');

  static ReleaseManifest parse(String text) {
    ReleaseAsset? download;
    String? notes;
    final skipped = <String>[];
    final otherWindows = <String>[];
    for (final raw in const LineSplitter().convert(text)) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      final match = _line.firstMatch(line);
      if (match == null) {
        skipped.add(line);
        continue;
      }
      final name = match.group(2)!;
      final asset = ReleaseAsset.tryParse(name, match.group(1)!);
      if (asset != null) {
        download ??= asset;
      } else if (name == ReleaseFeed.notesName) {
        notes ??= match.group(1)!.toLowerCase();
      } else if (name.contains('_windows_x64')) {
        otherWindows.add(line);
      }
    }
    // A Windows file under a name this build does not read matters only when
    // the one it does read is missing: then a rename this build was not taught
    // would read as "nothing newer", with nothing in the log. Beside the
    // download it is noise - the 0.18 releases still list their raw ZIP.
    if (download == null) skipped.addAll(otherWindows);
    return ReleaseManifest._(
      download: download,
      notesSha256: notes,
      skipped: skipped,
    );
  }
}

/// A published release the app could move to.
class ReleaseCandidate {
  const ReleaseCandidate({
    required this.track,
    required this.download,
    this.notesSha256,
  });

  final ReleaseTrack track;

  /// The release's Windows download, which an installed copy runs to update
  /// itself and a portable one is sent to the release page for.
  final ReleaseAsset download;

  /// What the release's `SHA256SUMS` gives for its notes, lower-case hex as
  /// [ReleaseManifest.notesSha256] reads it, or null when the release was
  /// published without them.
  final String? notesSha256;

  AppVersion get version => download.version;

  /// Where the release's notes are, through the track like [downloadUrl].
  Uri get notesUrl =>
      Uri.parse('${ReleaseFeed.downloadBase(track)}/${ReleaseFeed.notesName}');

  /// Where the release is described, for a copy that cannot update itself.
  Uri get pageUrl => switch (track) {
    ReleaseTrack.stable => Uri.parse('${ReleaseFeed.releasesUrl}/latest'),
    ReleaseTrack.dev => Uri.parse('${ReleaseFeed.releasesUrl}/tag/dev'),
  };

  /// Where [download] comes from.
  ///
  /// Through the track rather than the tag, so this never has to know how a
  /// release is tagged. A release replaced between the check and the
  /// download makes this a 404, which the installer reports as
  /// [ReleaseGoneException].
  Uri get downloadUrl =>
      Uri.parse('${ReleaseFeed.downloadBase(track)}/${download.name}');
}

/// A file the feed named is not there: its release was replaced - the `dev`
/// one is, on every push to `main` - or a newer release took `latest` between
/// the check and the download, or the release lists a file whose upload has
/// not finished or never did.
///
/// What a 404 on a file the feed named becomes, so a caller tests a type and
/// not a status code. What it means stays with the caller.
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

/// A file the feed named whose bytes are not the ones the release's
/// `SHA256SUMS` lists: a downloaded installer, or the release's notes.
///
/// Here, beside [ReleaseGoneException], because the feed and the installer
/// both throw it, so a caller tests a type.
class UpdateIntegrityException implements Exception {
  UpdateIntegrityException(this.name, this.expected, this.actual);

  final String name;
  final String expected;
  final String actual;

  @override
  String toString() =>
      'UpdateIntegrityException: $name has SHA-256 $actual, the release lists '
      '$expected';
}

/// Fetches a URL's body as text. Throws [AppHttpException] on a status other
/// than 2xx.
typedef FetchText = Future<String> Function(Uri uri);

/// What a read of the feed found: the release on offer, if any; what went
/// wrong on the way without stopping it, one sentence each, for the log; and
/// the tracks it could not read at all, whose silence says nothing about
/// what they offer.
typedef ReleaseRead = ({
  ReleaseCandidate? candidate,
  List<String> problems,
  Set<ReleaseTrack> unread,
});

/// Reads the published releases.
class ReleaseFeed {
  ReleaseFeed({FetchText? fetchText}) : _fetchText = fetchText ?? _fetch;

  /// The repository the releases are published from. The About page links
  /// it too, so the two cannot name different repositories.
  static const String repoUrl = 'https://github.com/DarkFlippers/qUnleashed';

  static const String releasesUrl = '$repoUrl/releases';

  /// The asset that carries a release's notes: its page's body, which
  /// `auto-release.yml` writes into `dist/` before `checksums.sh` hashes
  /// everything there - so `SHA256SUMS` lists it - and uploads beside the
  /// downloads, to be read the same way, without the API.
  static const String notesName = 'RELEASE_NOTES.md';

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
  /// [ReleaseRead.problems] and [ReleaseRead.unread] rather than thrown: that
  /// prerelease is deleted and published again on every push to `main`, so
  /// there is none while the release job uploads, and none at all after a job
  /// that failed between the two. `releases/latest` always exists, so a 404
  /// there means the latest release has no `SHA256SUMS` - a release made by
  /// hand - and throws like any other failure.
  Future<ReleaseRead> read(ReleaseTrack track) async {
    final String text;
    try {
      text = await _fetchText(manifestUrl(track));
    } catch (e) {
      final gone = ReleaseGoneException.of(e, track);
      if (gone == null || track != ReleaseTrack.dev) rethrow;
      return (
        candidate: null,
        problems: ['no dev release: ${gone.url}'],
        unread: const {ReleaseTrack.dev},
      );
    }
    final manifest = ReleaseManifest.parse(text);
    final download = manifest.download;
    return (
      candidate: download == null
          ? null
          : ReleaseCandidate(
              track: track,
              download: download,
              notesSha256: manifest.notesSha256,
            ),
      problems: [
        for (final line in manifest.skipped) '${track.name}: skipped "$line"',
      ],
      unread: const <ReleaseTrack>{},
    );
  }

  /// The newest release [channel] offers, read from every track it covers.
  ///
  /// One track failing does not hide the other: Development still offers a
  /// dev build while the latest release cannot be read, the failure is one
  /// of the [ReleaseRead.problems], and the track is in
  /// [ReleaseRead.unread]. Throws only when every track failed.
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
    final unread = <ReleaseTrack>{};
    for (final o in outcomes) {
      final read = o.read;
      if (read == null) {
        problems.add('${o.track.name}: ${o.error}');
        unread.add(o.track);
        continue;
      }
      problems.addAll(read.problems);
      unread.addAll(read.unread);
      final c = read.candidate;
      if (c != null && (best == null || c.version > best.version)) best = c;
    }
    return (candidate: best, problems: problems, unread: unread);
  }

  /// [release]'s notes as Markdown, without the version line above them and
  /// the link below them, or null when the release has none - published
  /// before the notes were, or with nothing written but those.
  ///
  /// The version line - `version: 0.18.2 (109801)` on a release,
  /// `version: 0.19.0-dev (110060) | commit: cc00279` on a dev build - says
  /// what the prompt's title says already, but for the build number on a
  /// release and the commit on a dev build, which go with it. The link, a dev
  /// build's last line, is `[All changes](...)` to `CHANGELOG.md` on GitHub:
  /// a source file in a browser, for whoever reads the release page, not for
  /// a user deciding whether to update. Both are matched on the text
  /// `release_body.sh` and `auto-release.yml` write, which say so, and a test
  /// pins that text.
  ///
  /// Checked against the digest [release]'s `SHA256SUMS` gave, and an
  /// [UpdateIntegrityException] when it differs: the `dev` release is
  /// replaced on every push to `main`, so notes read after the check can be
  /// the next build's, and one build's notes must not be shown as another's.
  Future<String?> readNotes(ReleaseCandidate release) async {
    final digest = release.notesSha256;
    if (digest == null) return null;
    final text = await _fetchText(release.notesUrl);
    final actual = sha256.convert(utf8.encode(text)).toString();
    if (actual != digest) {
      throw UpdateIntegrityException(notesName, digest, actual);
    }
    // Trimmed first, so a blank line after the link would not hide it. The
    // published file ends in a single newline, which LineSplitter drops; one
    // written by hand, or by `gh release view --jq .body`, ends in more.
    final lines = const LineSplitter().convert(text.trimRight());
    final start = lines.isNotEmpty && lines.first.startsWith('version: ')
        ? 1
        : 0;
    final end = lines.isNotEmpty && lines.last.startsWith('[All changes](')
        ? lines.length - 1
        : lines.length;
    final body = lines.sublist(start, end).join('\n').trim();
    return body.isEmpty ? null : body;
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
