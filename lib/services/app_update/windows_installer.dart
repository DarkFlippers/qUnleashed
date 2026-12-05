import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import 'package:window_manager/window_manager.dart';

import '../http/app_http.dart';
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

/// Runs a newer installer over the installed copy of the app.
///
/// The other half of `windows/packaging/qunleashed.iss`, which documents the
/// switches this passes. The sequence is: download the setup beside the last
/// one, check it against the release's `SHA256SUMS`, start it detached, and
/// close the app the normal way so the Flipper link is released and reports
/// are flushed (`AppShutdown`). The setup waits for this process to exit
/// (`/WAITPID`), installs silently, and starts the new version (`/RELAUNCH`).
///
/// The app is closed only once the setup has started. A setup that cannot be
/// started - Smart App Control refusing an unsigned file, a missing temp
/// folder - leaves the app running with the failure on screen.
class WindowsInstaller {
  WindowsInstaller({
    String? executablePath,
    Future<Directory> Function()? workDirectory,
    DownloadToFile? download,
    StartDetached? startDetached,
    Future<void> Function()? quit,
    int? processId,
  }) : _executablePath = executablePath ?? Platform.resolvedExecutable,
       _workDirectory = workDirectory ?? _defaultWorkDirectory,
       _download = download ?? _defaultDownload,
       _startDetached = startDetached ?? _defaultStart,
       _quit = quit ?? windowManager.close,
       _processId = processId ?? pid;

  /// The file the installer puts beside the executable. Its name is
  /// `MarkerName` in `qunleashed.iss`; the two must agree.
  static const String markerName = '.qunleashed-installation';

  /// The setup's own log, beside the download. The setup runs with no window,
  /// so after a failed update this file is the only account of what it did.
  static const String setupLogName = 'setup.log';

  final String _executablePath;
  final Future<Directory> Function() _workDirectory;
  final DownloadToFile _download;
  final StartDetached _startDetached;
  final Future<void> Function() _quit;
  final int _processId;

  static Future<Directory> _defaultWorkDirectory() async {
    final temp = await getTemporaryDirectory();
    return Directory('${temp.path}${Platform.pathSeparator}qunleashed-update');
  }

  static Future<void> _defaultDownload(
    Uri uri,
    String path, {
    void Function(int received, int? total)? onProgress,
  }) => AppHttp.downloadToFile(uri, path, onProgress: onProgress);

  static Future<void> _defaultStart(
    String executable,
    List<String> arguments,
  ) async {
    await Process.start(executable, arguments, mode: ProcessStartMode.detached);
  }

  /// Whether this copy was put here by the installer, and so may replace
  /// itself by running the next one.
  ///
  /// A portable copy - the self-extracting EXE, which unpacks to a temporary
  /// folder per version, or an unpacked ZIP - has no such file. Running the
  /// installer from one would install a second copy somewhere else and leave
  /// the user starting the old one.
  Future<bool> isInstalled() async {
    final dir = File(_executablePath).parent.path;
    return File('$dir${Platform.pathSeparator}$markerName').exists();
  }

  /// Downloads, verifies and starts [release]'s installer, then closes the
  /// app. [onLaunching] runs between the check and the start.
  ///
  /// Throws when the release has no installer, the download fails, the bytes
  /// do not match, or the setup cannot be started; the app stays open in each
  /// case.
  Future<void> install(
    ReleaseCandidate release, {
    void Function(int received, int? total)? onProgress,
    void Function()? onLaunching,
  }) async {
    final asset = release.setup;
    if (asset == null) {
      throw StateError('${release.version} has no Windows installer');
    }
    final dir = await _workDirectory();
    await dir.create(recursive: true);
    final sep = Platform.pathSeparator;
    final path = '${dir.path}$sep${asset.name}';
    await _download(release.downloadUrl(asset), path, onProgress: onProgress);

    final file = File(path);
    final actual = (await sha256.bind(file.openRead()).first).toString();
    if (actual != asset.sha256) {
      // Not left for a later run to find: a file that failed its check is not
      // one anything should start.
      await file.delete();
      throw UpdateIntegrityException(asset.name, asset.sha256, actual);
    }

    onLaunching?.call();
    await _startDetached(path, [
      '/VERYSILENT',
      '/SUPPRESSMSGBOXES',
      '/NORESTART',
      '/CLOSEAPPLICATIONS',
      '/WAITPID=$_processId',
      '/RELAUNCH=1',
      '/LOG=${dir.path}$sep$setupLogName',
    ]);
    await _quit();
  }

  /// Removes installers left by an earlier update, keeping the setup's log.
  ///
  /// Each is tens of megabytes, and the new version starts from inside the
  /// setup that installed it, so nothing else would ever remove them. The log
  /// is kept: it is the record of the last update, and a few kilobytes.
  ///
  /// Throws when the folder cannot be listed or a file cannot be removed; the
  /// caller decides what that is worth. A setup still finishing its own exit
  /// holds its file open for a moment after the new version starts, so a
  /// failure here is expected now and then and costs only disk until the next
  /// start.
  Future<void> removeOldDownloads() async {
    final dir = await _workDirectory();
    if (!await dir.exists()) return;
    await for (final entry in dir.list()) {
      if (entry is File && entry.path.toLowerCase().endsWith('.exe')) {
        await entry.delete();
      }
    }
  }
}
