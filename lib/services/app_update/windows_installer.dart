import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:window_manager/window_manager.dart';

import '../../components/path.dart';
import '../http/app_http.dart';
import '../logging.dart';
import '../storage/paths.dart';
import '../windows_setup/switches.dart';
import 'app_version.dart';
import 'release_feed.dart';

/// Streams [uri] into [path]. Leaves nothing behind when it fails.
typedef DownloadToFile = Future<void> Function(
  Uri uri,
  String path, {
  void Function(int received, int? total)? onProgress,
});

/// Starts [executable] so that it outlives this process.
typedef StartDetached = Future<void> Function(
  String executable,
  List<String> arguments,
);

/// The real [StartDetached].
Future<void> startDetached(String executable, List<String> arguments) async {
  await Process.start(executable, arguments, mode: ProcessStartMode.detached);
}

/// A downloaded installer whose bytes are not the ones the release lists.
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

/// The setup started, but the app could not close itself for it.
///
/// Not a failed update: the setup waits a minute for this process and then
/// has the Restart Manager close it, installs, and starts the new version.
class UpdateHandoffException implements Exception {
  UpdateHandoffException(this.cause);

  final Object cause;

  @override
  String toString() =>
      'UpdateHandoffException: the setup started, but closing the app failed: '
      '$cause';
}

/// Runs a newer installer over the installed copy of the app.
///
/// The sequence is: download the release's Windows file into
/// `%TEMP%\qunleashed-update`, check it against the release's `SHA256SUMS`,
/// note which version it is for, start it detached with an [AppUpdateRequest],
/// wait for its window to say it is up, and close the app the normal way so
/// the Flipper link is released and reports are flushed (`AppShutdown`).
/// That file opens its window at "Updating qUnleashed…" and runs the setup it
/// carries with [AppUpdateRequest.setupSwitches], which `qunleashed.iss`
/// documents: the setup waits for this process to exit (`/WAITPID`),
/// installs silently, and starts the new version (`/RELAUNCH`).
///
/// A setup that fails starts the copy still installed instead, which finds
/// the note and says so - [takeUnfinishedUpdate]. The note is also how a
/// window that never opened is found out.
///
/// The app is closed only once the download has started. One that cannot be
/// started - an antivirus or Smart App Control refusing an unsigned file -
/// leaves the app running with the failure on screen.
class WindowsInstaller {
  WindowsInstaller({
    String? executablePath,
    Future<Directory> Function()? workDirectory,
    DownloadToFile? download,
    StartDetached? startDetached,
    Future<void> Function()? quit,
    int? processId,
    this.windowWait = const Duration(seconds: 30),
  }) : _executablePath = executablePath ?? Platform.resolvedExecutable,
       _workDirectory = workDirectory ?? appUpdateDirectory,
       _download = download ?? _defaultDownload,
       _startDetached = startDetached ?? _startDetachedForReal,
       _quit = quit ?? windowManager.close,
       _processId = processId ?? pid;

  /// The file the installer puts beside the executable. Its name is
  /// `MarkerName` in `qunleashed.iss`; the two must agree.
  static const String markerName = '.qunleashed-installation';

  /// The setup's own log, beside the download. The setup shows nothing of its
  /// own, and the window over it closes when it ends, so after a failed
  /// update this file is the only account of what it did.
  static const String setupLogName = 'setup.log';

  /// The version an update was started for, written just before the setup
  /// starts and read back by [takeUnfinishedUpdate].
  static const String pendingName = 'pending-update.txt';

  /// [AppUpdateRequest.ready]'s file, which the download's window deletes once
  /// it is on screen.
  static const String readyName = 'update-window.ready';

  /// How long the app stays open for the download's window. Past it the app
  /// closes all the same: the window is slow - an antivirus scanning what
  /// it unpacked - or not coming, and either way the setup is waiting for
  /// this process.
  final Duration windowWait;

  /// How much of [setupLogName] a failed update reports: the end, where Inno
  /// Setup writes why it stopped.
  static const int setupLogTailLines = 20;

  final String _executablePath;
  final Future<Directory> Function() _workDirectory;
  final DownloadToFile _download;
  final StartDetached _startDetached;
  final Future<void> Function() _quit;
  final int _processId;

  static Future<void> _defaultDownload(
    Uri uri,
    String path, {
    void Function(int received, int? total)? onProgress,
  }) => AppHttp.downloadToFile(uri, path, onProgress: onProgress);

  // The parameter is named `startDetached` as well, which shadows the
  // top-level one in the initializer list.
  static const StartDetached _startDetachedForReal = startDetached;

  /// Whether this copy was put here by the installer, and so may replace
  /// itself by running the next one.
  ///
  /// A portable copy - the download run without installing, which unpacks to
  /// a temporary folder per download - has no such file. Updating one in place
  /// would install a second copy somewhere else and leave the user starting
  /// the old one.
  Future<bool> isInstalled() async {
    final dir = File(_executablePath).parent.path;
    return File(pathJoin([dir, markerName])).exists();
  }

  /// Downloads, verifies and starts [release]'s installer, then closes the
  /// app once its window is up. [onLaunching] runs between the check and the
  /// start.
  ///
  /// Throws when the download fails - as [ReleaseGoneException] when the file
  /// is no longer published - the bytes do not match, or the download cannot
  /// be started; the app stays open in each case. Throws
  /// [UpdateHandoffException] when it started and only closing the app
  /// failed.
  Future<void> install(
    ReleaseCandidate release, {
    void Function(int received, int? total)? onProgress,
    void Function()? onLaunching,
  }) async {
    final asset = release.download;
    final dir = await _workDirectory();
    await dir.create(recursive: true);
    final path = pathJoin([dir.path, asset.name]);
    try {
      await _download(release.downloadUrl, path, onProgress: onProgress);
    } catch (e, st) {
      final gone = ReleaseGoneException.of(e, release.track);
      if (gone == null) rethrow;
      Error.throwWithStackTrace(gone, st);
    }

    final file = File(path);
    final actual = (await sha256.bind(file.openRead()).first).toString();
    if (actual != asset.sha256) {
      // Not left for a later run to find: a file that failed its check is not
      // one anything should start. Best effort, because a scanner may still
      // hold a file this fresh, and the mismatch is the news, not the delete.
      await _deleteIfPossible(file);
      throw UpdateIntegrityException(asset.name, asset.sha256, actual);
    }

    onLaunching?.call();
    final log = pathJoin([dir.path, setupLogName]);
    // The last update's log would otherwise be quoted for a setup that died
    // before it opened its own.
    await _deleteIfPossible(File(log));
    final pending = File(pathJoin([dir.path, pendingName]));
    await pending.writeAsString(release.version.toString(), flush: true);
    final ready = File(pathJoin([dir.path, readyName]));
    await ready.writeAsString('', flush: true);
    final request = AppUpdateRequest(
      appPid: _processId,
      log: log,
      ready: ready.path,
    );
    try {
      await _startDetached(path, request.toArgs());
    } catch (_) {
      // Best effort, so the start's own error is the one thrown. A note left
      // behind reports at the next start an update to this version that did
      // not take - which is true.
      await _deleteIfPossible(pending);
      await _deleteIfPossible(ready);
      rethrow;
    }
    await _waitForWindow(ready);
    try {
      await _quit();
    } catch (e) {
      throw UpdateHandoffException(e);
    }
  }

  /// Waits for the download's window to delete [ready], for at most
  /// [windowWait]: the app stays on screen, saying it is installing, until
  /// the window that goes on from there is.
  Future<void> _waitForWindow(File ready) async {
    final clock = Stopwatch()..start();
    while (await ready.exists()) {
      if (clock.elapsed >= windowWait) {
        // Caught: the setup is waiting for this process either way, and an
        // update that does not take is reported from the note at the next
        // start. A window this slow is still worth knowing of.
        LogService.caught(
          '[AppUpdate] the update window did not open within '
          '${windowWait.inSeconds} s; closing for the setup all the same',
        );
        await _deleteIfPossible(ready);
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  /// What became of the last update this copy started. The note is removed
  /// whatever it says, as far as it can be; one that cannot be read throws
  /// and stays, for the next start.
  ///
  /// Null when there was none, or when this copy is that version or newer -
  /// the update took. Otherwise the setup ran and left [current] in place, and
  /// the result says which version it was for and how its log ends.
  Future<String?> takeUnfinishedUpdate(AppVersion current) async {
    final dir = await _workDirectory();
    final pending = File(pathJoin([dir.path, pendingName]));
    if (!await pending.exists()) return null;
    final target = (await pending.readAsString()).trim();
    final version = AppVersion.tryParse(target);
    final report = version != null && version.compareTo(current) <= 0
        ? null
        : 'the setup for $target left $current installed; '
              '$setupLogName ends:\n${await _setupLogTail(dir)}';
    // Best effort, and after the report is made: a note that will not go is
    // read again at the next start, and says the same true thing.
    await _deleteIfPossible(pending);
    return report;
  }

  Future<String> _setupLogTail(Directory dir) =>
      logTail(File(pathJoin([dir.path, setupLogName])));

  /// The last [setupLogTailLines] lines of a setup's [log], where Inno Setup
  /// writes why it stopped; or a few words saying why there are none.
  static Future<String> logTail(File log) async {
    final List<String> lines;
    final name = log.uri.pathSegments.last;
    try {
      if (!await log.exists()) return 'no $name';
      // Tolerant: a setup killed mid-write can leave half a character.
      lines = await log.readAsLines(
        encoding: const Utf8Codec(allowMalformed: true),
      );
    } on FileSystemException catch (e) {
      return 'unreadable ($e)';
    }
    if (lines.isEmpty) return 'empty';
    final from = lines.length > setupLogTailLines
        ? lines.length - setupLogTailLines
        : 0;
    return lines.sublist(from).join('\n');
  }

  /// Deletes [file] when it can. What a file left behind costs is said where
  /// this is called.
  static Future<void> _deleteIfPossible(FileSystemEntity file) async {
    try {
      await file.delete();
    } on FileSystemException {
      // Absent already, or held: a setup finishing its own exit, a scanner
      // reading a fresh download. A temp-file cleanup - CLAUDE.md's example
      // of a catch that is fine to leave empty.
    }
  }

  /// Removes installers left by an earlier update, keeping the setup's log.
  ///
  /// Each is tens of megabytes, and the new version starts from inside the
  /// setup that installed it, so nothing else would ever remove them. The log
  /// is kept: it is the record of the last update, and a few kilobytes.
  ///
  /// Best effort, file by file. The download that started the new version
  /// is usually still running when it starts - removing what it unpacked,
  /// once its window has closed - so the last one tends to stay until the
  /// start after; it costs only disk, and every start tries again. Throws
  /// only when the folder cannot be listed.
  Future<void> removeOldDownloads() async {
    final dir = await _workDirectory();
    if (!await dir.exists()) return;
    await for (final entry in dir.list()) {
      if (entry is File && entry.path.toLowerCase().endsWith('.exe')) {
        await _deleteIfPossible(entry);
      }
    }
  }
}
