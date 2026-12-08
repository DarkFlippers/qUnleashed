import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/app_update/app_version.dart';
import 'package:qunleashed/services/app_update/release_feed.dart';
import 'package:qunleashed/services/build_identity.dart';
import 'package:qunleashed/services/http/app_http.dart';

import 'app_update_fakes.dart';

final _b = 'B' * 64;
final _c = 'c' * 64;

/// A `SHA256SUMS` the way `checksums.sh` writes it: `sha256sum -b`, so a `*`
/// before every name, one line per asset of every platform.
String _sums(String version, {bool windows = true}) => [
  '$_c *qunleashed_${version}_android_universal.apk',
  if (windows) '$_b *qunleashed_${version}_windows_x64.exe',
  '$_c *qunleashed_${version}_macos_universal.dmg',
].join('\n');

void main() {
  group('AppVersion', () {
    test('reads a release and a dev build in the asset spelling', () {
      expect(AppVersion.tryParse('0.18.2'), const AppVersion(0, 18, 2));
      expect(
        AppVersion.tryParse('0.18.2-dev.109780'),
        const AppVersion(0, 18, 2, devBuild: 109780),
      );
      expect(AppVersion.tryParse('0.18.2-dev.109780')!.isDev, isTrue);
    });

    test('refuses anything else rather than guessing', () {
      for (final text in [
        '',
        'v0.18.2',
        '0.18',
        '0.18.2-dev',
        '0.18.2-beta.1',
        '0.18.2+109780',
        '99999999999999999999.0.0',
      ]) {
        expect(AppVersion.tryParse(text), isNull, reason: text);
      }
    });

    test('orders by version first, then a release over its dev builds', () {
      final ordered = [
        '0.18.1',
        '0.18.2-dev.109000',
        '0.18.2-dev.109780',
        '0.18.2',
        '0.18.3-dev.100',
        '0.19.0',
        '1.0.0',
      ].map((t) => AppVersion.tryParse(t)!).toList();
      for (var i = 0; i < ordered.length - 1; i++) {
        expect(
          ordered[i + 1] > ordered[i],
          isTrue,
          reason: '${ordered[i + 1]} should follow ${ordered[i]}',
        );
        expect(ordered[i] > ordered[i + 1], isFalse);
      }
      expect(
        AppVersion.tryParse('0.18.2')!
            .compareTo(AppVersion.tryParse('0.18.2')!),
        0,
      );
    });

    test('the running build: a release, a dev build, and none for local', () {
      expect(
        AppVersion.ofBuild(fakeStamp('0.18.2', '109790', BuildChannel.release)),
        const AppVersion(0, 18, 2),
      );
      expect(
        AppVersion.ofBuild(fakeStamp('0.18.2', '109780', BuildChannel.dev)),
        const AppVersion(0, 18, 2, devBuild: 109780),
      );
      expect(
        AppVersion.ofBuild(fakeStamp('0.18.2', '109780', BuildChannel.local)),
        isNull,
      );
      expect(AppVersion.ofBuild(fakeStamp('', '', BuildChannel.dev)), isNull);
    });

    test('a dev build with no number is not compared at all', () {
      // CI always stamps one. Inventing one - 0, say - would be compared, and
      // shown on the update screen, as if it were real.
      expect(
        AppVersion.ofBuild(fakeStamp('0.18.2', '', BuildChannel.dev)),
        isNull,
      );
    });

    test('label matches the build line at the foot of the Tools screen', () {
      expect(AppVersion.tryParse('0.18.2')!.label, '0.18.2');
      expect(
        AppVersion.tryParse('0.18.2-dev.109780')!.label,
        '0.18.2-dev · 109780',
      );
      expect(
        AppVersion.tryParse('0.18.2-dev.109780').toString(),
        '0.18.2-dev.109780',
      );
    });
  });

  group('ReleaseManifest', () {
    test('finds the Windows download, and its version', () {
      final download = ReleaseManifest.parse(_sums('0.18.2-dev.109780'))
          .download!;
      expect(download.name, 'qunleashed_0.18.2-dev.109780_windows_x64.exe');
      // Lower-cased, so a comparison with a computed digest is exact.
      expect(download.sha256, 'b' * 64);
      expect(download.version, const AppVersion(0, 18, 2, devBuild: 109780));
    });

    test('no Windows file is no download, not an error', () {
      final manifest = ReleaseManifest.parse(_sums('0.18.1', windows: false));
      expect(manifest.download, isNull);
      expect(manifest.skipped, isEmpty);
    });

    test('reads text-mode lines and Windows line endings too', () {
      final manifest = ReleaseManifest.parse(
        '$_b  qunleashed_0.18.2_windows_x64.exe\r\n',
      );
      expect(manifest.download!.version, const AppVersion(0, 18, 2));
    });

    test('keeps what it can read and names what it could not', () {
      final manifest = ReleaseManifest.parse(
        'not a checksum line\n${_sums('0.18.2')}\n${'d' * 63} *short.exe',
      );
      expect(manifest.download!.version, const AppVersion(0, 18, 2));
      expect(manifest.skipped, [
        'not a checksum line',
        '${'d' * 63} *short.exe',
      ]);
    });

    test('names the notes digest, lower-cased, and only when listed', () {
      final manifest = ReleaseManifest.parse(
        '${_sums('0.19.0')}\n${'E' * 64} *RELEASE_NOTES.md',
      );
      expect(manifest.notesSha256, 'e' * 64);
      // A line it reads, not one it could not.
      expect(manifest.skipped, isEmpty);
      // As every release published before the notes were.
      expect(ReleaseManifest.parse(_sums('0.18.2')).notesSha256, isNull);
    });

    test('notes alone are not a download', () {
      final manifest = ReleaseManifest.parse(
        '${_sums('0.19.0', windows: false)}\n$_c *RELEASE_NOTES.md',
      );
      expect(manifest.download, isNull);
      expect(manifest.notesSha256, _c);
    });

    test('another Windows name is news only with no download beside it', () {
      // The 0.18 releases: the download, and a raw ZIP beside it.
      final zip = '$_c *qunleashed_0.18.1_windows_x64_raw.zip';
      var manifest = ReleaseManifest.parse('${_sums('0.18.1')}\n$zip');
      expect(manifest.download!.version, const AppVersion(0, 18, 1));
      expect(manifest.skipped, isEmpty);

      // A rename this build was not taught. Read as no download, it would
      // be "nothing newer" with nothing in the log.
      final renamed = '$_b *qunleashed_0.19.1_windows_x64_setup.exe';
      manifest = ReleaseManifest.parse(
        '${_sums('0.19.1', windows: false)}\n$renamed',
      );
      expect(manifest.download, isNull);
      expect(manifest.skipped, [renamed]);
    });
  });

  group('release notes', () {
    const notes =
        'version: 0.19.0 (110100)\n'
        '\n'
        '## Main changes\n'
        '- Tools: **Something new** (by @a | PR #1)\n';

    Future<(String?, List<Uri>)> readNotes(
      String served, {
      String? listed,
      ReleaseTrack track = ReleaseTrack.stable,
    }) async {
      final asked = <Uri>[];
      final feed = ReleaseFeed(
        fetchText: (uri) async {
          asked.add(uri);
          return uri.pathSegments.last == ReleaseFeed.notesName
              ? served
              : fakeSums('0.19.0', notes: listed);
        },
      );
      final release = (await feed.read(track)).candidate!;
      asked.clear();
      return (await feed.readNotes(release), asked);
    }

    test('come from the track like the download, not the API', () async {
      final (_, stable) = await readNotes(notes, listed: notes);
      expect(
        stable.single.toString(),
        'https://github.com/DarkFlippers/qUnleashed/releases/latest/download/RELEASE_NOTES.md',
      );
      final (_, dev) = await readNotes(
        notes,
        listed: notes,
        track: ReleaseTrack.dev,
      );
      expect(
        dev.single.toString(),
        'https://github.com/DarkFlippers/qUnleashed/releases/download/dev/RELEASE_NOTES.md',
      );
    });

    test('lose the version line, which the prompt names already', () async {
      final (text, _) = await readNotes(notes, listed: notes);
      expect(
        text,
        '## Main changes\n- Tools: **Something new** (by @a | PR #1)',
      );
    });

    test('are checked against their UTF-8 digest, past ASCII too', () async {
      // 0.18.2's notes had an ellipsis, the 0.19 changelog carried an arrow
      // for a day, and a dev build with no bullet lists commit subjects, one
      // of which has a section sign.
      const served =
          'version: 0.19.0 (110100)\n'
          '\n'
          '## Main changes\n'
          '- Tools: **Keys → sectors**, as ADR 0018 §6.4 says (by @a | PR #1)\n';
      // The SHA-256 of these characters as UTF-8, computed outside Dart, so
      // the fake's digest is pinned as well as the feed's.
      expect(
        notesDigest(served),
        '7d96770b6c1be50bb979516d635da29ca401eec35a33eb6a5b2082d6be2d8d07',
      );
      final (text, _) = await readNotes(served, listed: served);
      expect(text, contains('Keys → sectors'));
    });

    test('lose the link to the whole changelog, which leaves the app', () async {
      // A dev build's body as `release_body.sh` writes it.
      const dev =
          'version: 0.19.0-dev (110060) | commit: cc00279\n'
          '\n'
          '## New in this build\n'
          '- Tools: **Something new** (by @a | PR #1)\n'
          '\n'
          '[All changes](https://github.com/DarkFlippers/qUnleashed/blob/cc002794/CHANGELOG.md)\n';
      final (text, _) = await readNotes(
        dev,
        listed: dev,
        track: ReleaseTrack.dev,
      );
      expect(
        text,
        '## New in this build\n- Tools: **Something new** (by @a | PR #1)',
      );
    });

    test('lose the link with blank lines after it too', () async {
      const trailing =
          '## New in this build\n'
          '- Tools: **Something new** (by @a | PR #1)\n'
          '\n'
          '[All changes](https://example.com/CHANGELOG.md)\n'
          '\n'
          '\n';
      final (text, _) = await readNotes(trailing, listed: trailing);
      expect(
        text,
        '## New in this build\n- Tools: **Something new** (by @a | PR #1)',
      );
    });

    test('keep a link that is not the last line', () async {
      const linked =
          '## Main changes\n'
          '[All changes](https://example.com) and more\n'
          '- Tools: **Something new** (by @a | PR #1)';
      final (text, _) = await readNotes(linked, listed: linked);
      expect(text, linked);
    });

    test('keep a first line that is not the version', () async {
      const plain = '## New in this build\n- Fixed: **A thing** (by @a)';
      final (text, _) = await readNotes(plain, listed: plain);
      expect(text, plain);
    });

    test('with Windows line endings read the same', () async {
      final crlf = notes.replaceAll('\n', '\r\n');
      final (text, _) = await readNotes(crlf, listed: crlf);
      expect(
        text,
        '## Main changes\n- Tools: **Something new** (by @a | PR #1)',
      );
    });

    test('that say nothing past the version are none', () async {
      // A release with nothing written publishes its version line alone.
      const bare = 'version: 0.19.0 (110100)\n';
      final (text, _) = await readNotes(bare, listed: bare);
      expect(text, isNull);
    });

    test('a release that lists none is not asked for them', () async {
      final (text, asked) = await readNotes(notes);
      expect(text, isNull);
      expect(asked, isEmpty);
    });

    test('another build\'s notes are refused', () async {
      // The dev release replaced between the check and the read: the notes
      // served are the next build's, not the ones SHA256SUMS listed.
      final next = notes.replaceAll('Something new', 'Something newer');
      await expectLater(
        readNotes(next, listed: notes, track: ReleaseTrack.dev),
        throwsA(
          isA<UpdateIntegrityException>()
              .having((e) => e.name, 'name', ReleaseFeed.notesName)
              .having((e) => e.expected, 'expected', notesDigest(notes))
              .having((e) => e.actual, 'actual', notesDigest(next)),
        ),
      );
    });

    test('lose the version line and the link as CI writes them', () async {
      // Installed copies match how each one starts - `version: ` and
      // `[All changes](` - for good, so rewording either start in CI puts it
      // back into every prompt that shows it. Taken from the files that
      // write them, and put through the stripping as they stand, with the
      // link's `%s` filled in.
      final workflow = File('.github/workflows/auto-release.yml')
          .readAsStringSync();
      final versionLines = RegExp(
        r'^\s*body="(.*)"$',
        multiLine: true,
      ).allMatches(workflow).map((m) => m.group(1)!).toList();
      expect(versionLines, hasLength(2), reason: 'a release and a dev build');
      // The version line reaches the notes as the script's first line only
      // through this.
      expect(workflow, contains(r'--summary "$body"'));
      final script = File('.github/scripts/release_body.sh').readAsStringSync();
      final links = RegExp(r'''printf '\\n(.*)\\n' "\$link"''')
          .allMatches(script)
          .map((m) => m.group(1)!.replaceAll('%s', 'https://example.invalid'))
          .toList();
      expect(links, hasLength(2), reason: 'the link closes both dev shapes');

      for (final versionLine in versionLines) {
        for (final link in links) {
          final body = '$versionLine\n\n- A note\n\n$link\n';
          final (text, _) = await readNotes(body, listed: body);
          expect(text, '- A note', reason: '$versionLine ... $link');
        }
      }
    });
  });

  group('ReleaseFeed', () {
    test('reads each track from its fixed-name SHA256SUMS, not the API', () {
      expect(
        ReleaseFeed.manifestUrl(ReleaseTrack.stable).toString(),
        'https://github.com/DarkFlippers/qUnleashed/releases/latest/download/SHA256SUMS',
      );
      expect(
        ReleaseFeed.manifestUrl(ReleaseTrack.dev).toString(),
        'https://github.com/DarkFlippers/qUnleashed/releases/download/dev/SHA256SUMS',
      );
    });

    test(
      'downloads and pages go through the track, not a guessed tag',
      () async {
        final feed = ReleaseFeed(fetchText: (uri) async => _sums('0.18.2'));
        final stable = (await feed.read(ReleaseTrack.stable)).candidate!;
        expect(
          stable.downloadUrl.toString(),
          'https://github.com/DarkFlippers/qUnleashed/releases/latest/download/qunleashed_0.18.2_windows_x64.exe',
        );
        expect(
          stable.pageUrl.toString(),
          'https://github.com/DarkFlippers/qUnleashed/releases/latest',
        );
        final dev = (await feed.read(ReleaseTrack.dev)).candidate!;
        expect(
          dev.downloadUrl.toString(),
          'https://github.com/DarkFlippers/qUnleashed/releases/download/dev/qunleashed_0.18.2_windows_x64.exe',
        );
        expect(
          dev.pageUrl.toString(),
          'https://github.com/DarkFlippers/qUnleashed/releases/tag/dev',
        );
      },
    );

    test('a 404 on the dev track is no dev release, and says so', () async {
      final feed = ReleaseFeed(
        fetchText: (uri) async => throw AppHttpException(404, uri.toString()),
      );
      final read = await feed.read(ReleaseTrack.dev);
      expect(read.candidate, isNull);
      expect(read.problems.single, startsWith('no dev release'));
      // Which says nothing about the dev build a check found before.
      expect(read.unread, {ReleaseTrack.dev});
    });

    test('a 404 on the latest release is a failure', () async {
      // `releases/latest` always exists, so the 404 is its SHA256SUMS: a
      // release made by hand, which this check cannot read.
      final feed = ReleaseFeed(
        fetchText: (uri) async => throw AppHttpException(404, uri.toString()),
      );
      await expectLater(
        feed.read(ReleaseTrack.stable),
        throwsA(isA<AppHttpException>()),
      );
    });

    test('any other failure is a failure', () async {
      final feed = ReleaseFeed(
        fetchText: (uri) async => throw AppHttpException(503, uri.toString()),
      );
      await expectLater(
        feed.read(ReleaseTrack.dev),
        throwsA(isA<AppHttpException>()),
      );
    });

    test('lines it could not read are problems, named by track', () async {
      final feed = ReleaseFeed(
        fetchText: (uri) async => 'junk\n${_sums('0.18.2')}',
      );
      final read = await feed.read(ReleaseTrack.stable);
      expect(read.candidate!.version, const AppVersion(0, 18, 2));
      expect(read.problems, ['stable: skipped "junk"']);
      expect(read.unread, isEmpty);
    });

    test('Stable reads the release alone', () async {
      final asked = <Uri>[];
      final feed = ReleaseFeed(
        fetchText: (uri) async {
          asked.add(uri);
          return _sums('0.18.1');
        },
      );
      final read = await feed.newest(AppUpdateChannel.stable);
      expect(read.candidate!.track, ReleaseTrack.stable);
      expect(asked, [ReleaseFeed.manifestUrl(ReleaseTrack.stable)]);
    });

    test(
      'Development takes the newer of the dev build and the release',
      () async {
        Future<String> serve(String stable, String dev, Uri uri) async =>
            uri == ReleaseFeed.manifestUrl(ReleaseTrack.dev)
            ? _sums(dev)
            : _sums(stable);

        var feed = ReleaseFeed(
          fetchText: (uri) => serve('0.18.1', '0.18.2-dev.109780', uri),
        );
        var best = (await feed.newest(AppUpdateChannel.dev)).candidate!;
        expect(best.track, ReleaseTrack.dev);
        expect(best.version, const AppVersion(0, 18, 2, devBuild: 109780));

        // Just after a release, before the next push to main replaces `dev`.
        feed = ReleaseFeed(
          fetchText: (uri) => serve('0.18.2', '0.18.2-dev.109780', uri),
        );
        best = (await feed.newest(AppUpdateChannel.dev)).candidate!;
        expect(best.track, ReleaseTrack.stable);
        expect(best.version, const AppVersion(0, 18, 2));
      },
    );

    test('Development with no dev release falls back to the release', () async {
      final feed = ReleaseFeed(
        fetchText: (uri) async =>
            uri == ReleaseFeed.manifestUrl(ReleaseTrack.dev)
            ? throw AppHttpException(404, uri.toString())
            : _sums('0.18.1'),
      );
      final read = await feed.newest(AppUpdateChannel.dev);
      expect(read.candidate!.track, ReleaseTrack.stable);
      expect(read.problems.single, startsWith('no dev release'));
      expect(read.unread, {ReleaseTrack.dev});
    });

    test('Development still reads one track when the other fails', () async {
      final feed = ReleaseFeed(
        fetchText: (uri) async =>
            uri == ReleaseFeed.manifestUrl(ReleaseTrack.stable)
            ? throw AppHttpException(503, uri.toString())
            : _sums('0.18.2-dev.109780'),
      );
      final read = await feed.newest(AppUpdateChannel.dev);
      expect(read.candidate!.track, ReleaseTrack.dev);
      expect(read.problems.single, startsWith('stable: AppHttpException(503'));
      expect(read.unread, {ReleaseTrack.stable});
    });

    test('Development fails only when both tracks do', () async {
      final feed = ReleaseFeed(
        fetchText: (uri) async => throw AppHttpException(503, uri.toString()),
      );
      await expectLater(
        feed.newest(AppUpdateChannel.dev),
        throwsA(isA<AppHttpException>()),
      );
    });
  });
}
