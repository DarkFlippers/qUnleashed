import 'dart:async';

import 'package:qunleashed/services/app_update/app_version.dart';
import 'package:qunleashed/services/app_update/release_feed.dart';
import 'package:qunleashed/services/app_update/windows_installer.dart';
import 'package:qunleashed/services/build_identity.dart';
import 'package:qunleashed/services/http/app_http.dart';

final _hash = 'a' * 64;

/// The Windows line of a `SHA256SUMS` for [version].
String fakeSums(String version) =>
    '$_hash *qunleashed_${version}_windows_x64.exe';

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

  /// Thrown for every request.
  Object? error;

  /// Thrown for the stable track's requests only.
  Object? stableError;

  /// Holds the next request - that one only - until completed, so a test can
  /// let a later request overtake it.
  Completer<void>? holdNext;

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
    final hold = holdNext;
    holdNext = null;
    if (hold != null) await hold.future;
    final isDev = uri == ReleaseFeed.manifestUrl(ReleaseTrack.dev);
    final failure = error ?? (isDev ? null : stableError);
    if (failure != null) throw failure;
    final body = isDev ? dev : stable;
    if (body == null) throw AppHttpException(404, uri.toString());
    return body;
  }
}

/// Records what it was asked to run, and plays out an install the way the
/// real one does: progress, then [failure] or the launch, then
/// [handoffFailure] if set. [gate], when set, holds an install open before
/// the launch, for the states in between.
class FakeInstaller implements WindowsInstaller {
  bool installed = true;
  Object? failure;
  Object? handoffFailure;
  Completer<void>? gate;

  /// What the installer reports for each install, in order.
  List<(int, int?)> progress = [(100, 100)];

  /// What [takeUnfinishedUpdate] reports, once.
  String? unfinished;

  final List<ReleaseCandidate> runs = [];
  int cleanups = 0;

  // Never waited on: [install] plays out the launch without a window.
  @override
  Duration get windowWait => Duration.zero;

  @override
  Future<bool> isInstalled() async => installed;

  @override
  Future<void> install(
    ReleaseCandidate release, {
    void Function(int received, int? total)? onProgress,
    void Function()? onLaunching,
  }) async {
    runs.add(release);
    for (final (received, total) in progress) {
      onProgress?.call(received, total);
    }
    final wait = gate;
    if (wait != null) await wait.future;
    final error = failure;
    if (error != null) throw error;
    onLaunching?.call();
    final handoff = handoffFailure;
    if (handoff != null) throw UpdateHandoffException(handoff);
  }

  @override
  Future<String?> takeUnfinishedUpdate(AppVersion current) async {
    final report = unfinished;
    unfinished = null;
    return report;
  }

  @override
  Future<void> removeOldDownloads() async => cleanups++;
}
