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

    test('a Windows file it could not read leaves the track unread', () async {
      // Renamed in a release this build was not taught about: it may well be
      // newer, so the release is not an answer that nothing is.
      final feed = ReleaseFeed(
        fetchText: (uri) async =>
            '$_b *qunleashed_0.19.1_windows_x64_setup.exe\n',
      );
      final read = await feed.read(ReleaseTrack.stable);
      expect(read.candidate, isNull);
      expect(read.problems, hasLength(1));
      expect(read.unread, {ReleaseTrack.stable});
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
