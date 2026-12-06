import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:window_manager/window_manager.dart';

import '../../components/path.dart';
import '../http/app_http.dart';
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

/// The update window is up and runs the setup, but the app could not close
/// itself for it.
///
/// Not a failed update: the setup waits a minute for this process and then
/// has the Restart Manager close it, installs, and starts the new version.
class UpdateHandoffException implements Exception {
  UpdateHandoffException(this.cause);

  final Object cause;

  @override
  String toString() =>
      'UpdateHandoffException: the update window is up, but closing the app '
      'failed: $cause';
}

/// The download started, but its update window did not take the update:
/// [why] is what the download said, or how long the app waited. Nothing was
/// installed, and the app stays open.
class UpdateWindowException implements Exception {
  UpdateWindowException(this.why);

  final String why;

  @override
  String toString() => 'UpdateWindowException: $why';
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
/// The window says it is up by deleting [readyNameOf]'s file, and that
/// delete is a claim: the app gives up by deleting it first, past
/// [windowWait] or when the download writes into it that the window ended
/// without taking it, and a window that finds it gone closes without
/// installing. So one of the two goes on - the window with the update, or
/// the app with the failure on screen - and the user is never left with
/// neither. Only a file held past the app's tries, and let go before the
/// window's run out, lets both go on: the app says the update failed, and
/// the window, deleting the file once it is let go, installs all the same,
/// the Restart Manager closing the app for it. Held past the window's tries
/// too, the window closes without installing.
///
/// A setup that fails is shown in the window, with Retry. When its own code
/// ran, it also starts the copy still installed, which - the first time -
/// finds the note and says so: [takeUnfinishedUpdate].
class WindowsInstaller {
  WindowsInstaller({
    String? executablePath,
    Future<Directory> Function()? workDirectory,
    DownloadToFile? download,
    StartDetached? startDetached,
    Future<void> Function()? quit,
    int? processId,
    this.windowWait = const Duration(seconds: 60),
    String Function()? newAttempt,
  }) : _executablePath = executablePath ?? Platform.resolvedExecutable,
       _newAttempt = newAttempt ?? _timestamp,
       _workDirectory = workDirectory ?? appUpdateDirectory,
       _download = download ?? _defaultDownload,
       _startDetached = startDetached ?? _startDetachedForReal,
       _quit = quit ?? windowManager.close,
       _processId = processId ?? pid;

  /// The file the installer puts beside the executable. Its name is
  /// `MarkerName` in `qunleashed.iss`; the two must agree.
  static const String markerName = '.qunleashed-installation';

  /// The setup's own log, beside the download. The setup shows nothing of its
  /// own, so after a failed update this file is the only account of what it
  /// did.
  static const String setupLogName = 'setup.log';

  /// The version an update was started for, written just before the
  /// download starts and read back by [takeUnfinishedUpdate].
  static const String pendingName = 'pending-update.txt';

  /// [AppUpdateRequest.ready]'s file for an [attempt], which the download's
  /// window deletes once it is on screen. Empty, unless the download writes
  /// into it why no window will take it.
  static String readyNameOf(String attempt) => 'update-window-$attempt.ready';

  /// How long the app waits for the download's window before it gives up on
  /// the update. Long, because the download unpacks the whole app first and
  /// an antivirus may scan every file of it; a window that ends or will not
  /// start is reported by the download at once.
  final Duration windowWait;

  /// How much of [setupLogName] a failed update reports: the end, where Inno
  /// Setup writes why it stopped.
  static const int setupLogTailLines = 20;

  final String _executablePath;

  /// What sets an update's download and ready file apart from an earlier
  /// attempt's. After one that gave up, its download may still be running -
  /// and its window still coming - when the user tries again: the running
  /// download cannot be written over, and neither of them may take the new
  /// attempt's ready file for its own. The note and the log stay shared:
  /// they are the last attempt's.
  final String Function() _newAttempt;

  static String _timestamp() => '${DateTime.now().millisecondsSinceEpoch}';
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
  /// is no longer published - the bytes do not match, the download cannot be
  /// started, or its window does not come up ([UpdateWindowException]); the
  /// app stays open in each case, and nothing was installed. Throws
  /// [UpdateHandoffException] when the window is up and only closing the app
  /// failed.
  Future<void> install(
    ReleaseCandidate release, {
    void Function(int received, int? total)? onProgress,
    void Function()? onLaunching,
  }) async {
    final asset = release.download;
    final dir = await _workDirectory();
    await dir.create(recursive: true);
    final attempt = _newAttempt();
    final path = pathJoin([dir.path, '$attempt-${asset.name}']);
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
    final ready = File(pathJoin([dir.path, readyNameOf(attempt)]));
    try {
      await ready.writeAsString('', flush: true);
      await pending.writeAsString(release.version.toString(), flush: true);
      await _startDetached(
        path,
        AppUpdateRequest(
          appPid: _processId,
          log: log,
          ready: ready.path,
        ).toArgs(),
      );
      await _waitForWindow(ready);
    } catch (_) {
      // Nothing was installed, and the screen says so: a note left behind
      // would report it a second time at the next start. Best effort, so the
      // error that matters is the one thrown.
      await _deleteIfPossible(pending);
      await _deleteIfPossible(ready);
      rethrow;
    }
    try {
      await _quit();
    } catch (e) {
      throw UpdateHandoffException(e);
    }
  }

  /// Returns once the download's window has deleted [ready]: the app stays
  /// on screen, saying it is installing, until the window that goes on from
  /// there is.
  ///
  /// Throws [UpdateWindowException] once it has deleted [ready] itself, which
  /// a window opening later finds and closes without installing: when the
  /// download wrote into it why no window will take it, or past
  /// [windowWait]. The delete is tried again for a moment while the file is
  /// held, as the window tries its own. Held past that, it throws all the
  /// same, and says so - there is then no telling whether a window will take
  /// it, and an app that stays is the one outcome that never leaves the user
  /// with nothing.
  Future<void> _waitForWindow(File ready) async {
    final clock = Stopwatch()..start();
    while (true) {
      // The size, not the text: reading would open the file, and an open
      // file is one the window cannot delete.
      var size = 0;
      try {
        size = await ready.length();
      } on FileSystemException {
        if (!await ready.exists()) return;
      }
      final String? why;
      if (size > 0) {
        why = await _readIfPossible(ready) ?? 'the download gave no reason';
      } else if (clock.elapsed >= windowWait) {
        why = 'it did not open within ${windowWait.inSeconds} s';
      } else {
        why = null;
      }
      if (why != null) {
        for (var tries = 0; ; tries++) {
          try {
            await ready.delete();
            throw UpdateWindowException(why);
          } on FileSystemException {
            // Gone after all: the window took it a moment before.
            if (!await ready.exists()) return;
            if (tries >= 20) {
              // The record of the one outcome where both may go on, which
              // would otherwise read as a window that never came. Not when
              // the download wrote why: no window is coming then.
              throw UpdateWindowException(
                size > 0
                    ? why
                    : '$why; ${ready.path} could not be taken back, so a '
                          'window opening later may still install, and close '
                          'the app',
              );
            }
          }
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  static Future<String?> _readIfPossible(File file) async {
    try {
      // Lenient, as a read can meet the download half way through writing a
      // character.
      final text = (await file.readAsString(
        encoding: const Utf8Codec(allowMalformed: true),
      )).trim();
      return text.isEmpty ? null : text;
    } on FileSystemException {
      return null;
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
      // Absent already, or held: the download still running, a scanner
      // reading a fresh download. A temp-file cleanup - CLAUDE.md's example
      // of a catch that is fine to leave empty.
    }
  }

  /// Removes installers left by an earlier update, keeping the setup's log.
  ///
  /// Each is tens of megabytes, and the new version starts from inside the
  /// setup that installed it, so nothing else would ever remove them. The log
  /// is kept: it is the record of the last update, and a few kilobytes. So
  /// are ready files, the few bytes an update the app could not take back
  /// leaves: one may be the claim of an update another copy of the app is
  /// waiting on, and removing it would read as its window taking it.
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
