import 'dart:async';

import 'package:qunleashed/services/app_update/release_feed.dart';
import 'package:qunleashed/services/app_update/windows_installer.dart';
import 'package:qunleashed/services/build_identity.dart';
import 'package:qunleashed/services/http/app_http.dart';

final _hash = 'a' * 64;

/// The Windows lines of a `SHA256SUMS` for [version].
String fakeSums(String version, {bool setup = true}) => [
  '$_hash *qunleashed_${version}_windows_x64.exe',
  if (setup) '$_hash *qunleashed_${version}_windows_x64_setup.exe',
].join('\n');

BuildStamp fakeStamp(String version, String build, BuildChannel channel) =>
    BuildStamp(
      version: version,
      build: build,
      channel: channel,
      commit: '',
      flipperlibCommit: '',
      dartufbtCommit: '',
    );

/// Serves a `SHA256SUMS` per track, or a failure, and records the requests.
/// A track set to null answers 404, as a missing release does.
class FakeReleaseServer {
  String? stable = fakeSums('0.18.1');
  String? dev = fakeSums('0.18.2-dev.109780');
  Object? error;
  Completer<void>? gate;
  final List<Uri> asked = [];
  final _asked = StreamController<int>.broadcast();

  /// Waits for the timer, not the clock: done once [count] requests are in.
  Future<void> askedAtLeast(int count) async {
    if (asked.length >= count) return;
    await _asked.stream.firstWhere((n) => n >= count);
  }

  Future<String> fetch(Uri uri) async {
    asked.add(uri);
    _asked.add(asked.length);
    final wait = gate;
    if (wait != null) await wait.future;
    final failure = error;
    if (failure != null) throw failure;
    final body = uri == ReleaseFeed.manifestUrl(ReleaseTrack.dev)
        ? dev
        : stable;
    if (body == null) throw AppHttpException(404, uri.toString());
    return body;
  }
}

/// Records what it was asked to run. [gate], when set, holds an install
/// open until completed, for the states in between.
class FakeInstaller implements WindowsInstaller {
  bool installed = true;
  Object? failure;
  Completer<void>? gate;
  final List<ReleaseCandidate> runs = [];
  int cleanups = 0;

  @override
  Future<bool> isInstalled() async => installed;

  @override
  Future<void> install(
    ReleaseCandidate release, {
    void Function(int received, int? total)? onProgress,
    void Function()? onLaunching,
  }) async {
    runs.add(release);
    onProgress?.call(50, 100);
    final wait = gate;
    if (wait != null) await wait.future;
    final error = failure;
    if (error != null) throw error;
    onLaunching?.call();
  }

  @override
  Future<void> removeOldDownloads() async => cleanups++;
}
