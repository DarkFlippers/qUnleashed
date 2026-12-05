import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';

import '../build_identity.dart';
import '../guarded.dart';
import '../http/app_http.dart';
import '../logging.dart';
import '../progress_throttle.dart';
import 'app_version.dart';
import 'release_feed.dart';
import 'settings.dart';
import 'windows_installer.dart';

enum AppUpdateStatus {
  /// No check has finished yet.
  idle,

  /// A check the user asked for is running. A background check does not
  /// show itself, so the badge does not blink every few hours.
  checking,

  /// The channel has nothing newer than this build.
  upToDate,

  /// The channel has a newer build: [AppUpdateController.latest].
  available,

  /// The last check failed. A newer build found before it is still
  /// [AppUpdateController.latest] and still offered: a check the user asked
  /// for says it failed, and a background one changes nothing when a newer
  /// build is known.
  checkFailed,

  /// The installer is downloading.
  downloading,

  /// The installer has started and the app is closing for it.
  installing,

  /// The download, its check or the installer's start failed - this time,
  /// or, found at the next start, after the app had closed for it. The
  /// release is still [AppUpdateController.latest], so it can be tried again.
  installFailed,
}

/// Tells the user about a newer build of the app, and on Windows installs it.
///
/// Windows only: the one target with an installer that can replace the
/// running copy, and one where `PushService.isSupported` is false, so the
/// `app_dev` push never arrives either. The check alone would serve macOS and
/// Linux as well; ADR 0018 §8 says why it stops at Windows for now.
///
/// Checks once at [start] and every [interval] after, quietly: a background
/// check that fails keeps a newer build already found, and says so only in
/// Settings. A check the user asks for shows its progress.
///
/// I/O runs from [start], the timer and the user's taps, never from a build:
/// the screens read the fields below and listen.
class AppUpdateController extends ChangeNotifier {
  AppUpdateController({
    Future<BuildStamp> Function()? readStamp,
    ReleaseFeed? feed,
    AppUpdateSettings? settings,
    WindowsInstaller? installer,
    bool? platformSupported,
    this.interval = const Duration(hours: 6),
  }) : _readStamp = readStamp ?? BuildIdentity.resolve,
       _feed = feed ?? ReleaseFeed(),
       _settings = settings ?? AppUpdateSettings(),
       _ownsSettings = settings == null,
       _installer = installer ?? WindowsInstaller(),
       _platformSupported = platformSupported ?? Platform.isWindows;

  final Future<BuildStamp> Function() _readStamp;
  final ReleaseFeed _feed;
  final AppUpdateSettings _settings;

  /// Whether [_settings] was built here, and so is this object's to dispose.
  /// One handed in belongs to whoever handed it over.
  final bool _ownsSettings;
  final WindowsInstaller _installer;
  final bool _platformSupported;

  /// How often the background check repeats. Dev builds land with every push
  /// to `main`, several a day on a busy one; each check is one or two small
  /// downloads that do not touch the GitHub API.
  final Duration interval;

  bool _started = false;
  bool _disposed = false;
  Timer? _timer;

  /// Bumped by every check and every channel change. A check whose number is
  /// no longer current finished after something replaced it, and its answer
  /// is for a question nobody is asking any more.
  int _generation = 0;

  AppVersion? _current;
  bool _supported = false;
  bool _installed = false;
  AppUpdateChannel _channel = AppUpdateChannel.stable;
  AppUpdateStatus _status = AppUpdateStatus.idle;
  ReleaseCandidate? _latest;
  double? _progress;

  /// Whether this build checks at all: Windows, and a build CI made. A `local`
  /// build has nothing a published one is newer than. False until [start]
  /// has read the build.
  bool get supported => _supported;

  /// This build, or null when [supported] is false.
  AppVersion? get current => _current;

  AppUpdateChannel get channel => _channel;

  AppUpdateStatus get status => _status;

  /// The newer build the channel offers, or null with none found.
  ///
  /// Kept through a failed check and a failed install: it is what is known
  /// about the channel, and [status] is how the last attempt went.
  ReleaseCandidate? get latest => _latest;

  /// [latest], while it can be acted on: not while an install of it runs.
  /// What the screen's buttons and the rail badge show.
  ReleaseCandidate? get offer => busy ? null : _latest;

  /// Whether this copy was put here by the setup, as opposed to a portable
  /// one. Meaningful once [supported].
  bool get installed => _installed;

  /// How far the installer's download is, from 0 to 1; null before the size
  /// is known.
  double? get progress => _progress;

  /// Whether this copy can replace itself: it was installed by the setup,
  /// and the newer release has one. Otherwise the release page is where the
  /// newer build is, and [ReleaseCandidate.pageUrl] says which.
  bool get canInstall => _installed && _latest?.setup != null;

  bool get busy =>
      _status == AppUpdateStatus.downloading ||
      _status == AppUpdateStatus.installing;

  /// Reads the build and the stored channel, reports an update that did not
  /// take, removes the last update's download, checks once and starts the
  /// timer.
  ///
  /// Never throws: it runs unattended after `runApp`, and every step below
  /// either catches its own or is one that cannot fail.
  Future<void> start() async {
    if (_started) return;
    _started = true;
    final stamp = await _readStamp();
    final current = AppVersion.ofBuild(stamp);
    if (!_platformSupported || current == null || _disposed) return;
    await _settings.load();
    _installed = await _isInstalled();
    if (_disposed) return;
    _current = current;
    _channel =
        _settings.channel ??
        (current.isDev ? AppUpdateChannel.dev : AppUpdateChannel.stable);
    _supported = true;
    notifyListeners();
    var unfinished = false;
    if (_installed) {
      await guarded('[AppUpdate] reading how the last update went', () async {
        final report = await _installer.takeUnfinishedUpdate(current);
        if (report == null) return;
        unfinished = true;
        // Warn: the app closed for an update and came back as it was, or did
        // not come back by itself at all. The setup's own log is the only
        // account of why.
        LogService.warn('[AppUpdate] an update did not install: $report');
      });
      unawaited(
        guarded(
          '[AppUpdate] removing the last update download',
          _installer.removeOldDownloads,
        ),
      );
    }
    _timer = Timer.periodic(interval, (_) {
      unawaited(guarded('[AppUpdate] background check', () => _check(true)));
    });
    await _check(true);
    if (unfinished && _status == AppUpdateStatus.available) {
      _status = AppUpdateStatus.installFailed;
      notifyListeners();
    }
  }

  Future<bool> _isInstalled() async {
    try {
      return await _installer.isInstalled();
    } catch (e, st) {
      // Reads as portable: the update is offered as a download instead of
      // run in place, which still gets the user there.
      LogService.caught(
        '[AppUpdate] could not tell whether this copy is installed: '
        '${LogService.describe(e, st)}',
      );
      return false;
    }
  }

  /// Checks now, for the user who asked.
  Future<void> checkNow() => _check(false);

  /// Switches channel, remembers it, and checks the new one.
  Future<void> setChannel(AppUpdateChannel channel) async {
    if (!_supported || channel == _channel || busy) return;
    _channel = channel;
    _latest = null;
    _status = AppUpdateStatus.idle;
    _generation++;
    notifyListeners();
    await _settings.setChannel(channel);
    await _check(false);
  }

  Future<void> _check(bool quiet) async {
    if (!_supported || busy || _disposed) return;
    final generation = ++_generation;
    final channel = _channel;
    if (!quiet) {
      _status = AppUpdateStatus.checking;
      notifyListeners();
    }
    try {
      final read = await _feed.newest(channel);
      if (generation != _generation || _disposed) return;
      if (read.problems.isNotEmpty) {
        // The check still answered, from what it could read: a checksum line
        // that was not the shape this build expects, or one track of two that
        // failed. Otherwise either would surface only as an update nobody saw.
        LogService.caught(
          '[AppUpdate] ${channel.name} channel, ${read.problems.length} '
          'problem(s): ${read.problems.take(3).join(' | ')}',
        );
      }
      final found = read.candidate;
      if (found != null && found.version > _current!) {
        _latest = found;
        _status = AppUpdateStatus.available;
      } else {
        _latest = null;
        _status = AppUpdateStatus.upToDate;
      }
    } catch (e, st) {
      if (generation != _generation || _disposed) return;
      LogService.caught(
        '[AppUpdate] checking the ${channel.name} channel failed: '
        '${LogService.describe(e, st)}',
      );
      // Offline for an afternoon is not a reason to forget a newer build
      // already found, nor to say so in red where nobody asked.
      if (!quiet || _latest == null) {
        _status = AppUpdateStatus.checkFailed;
      }
    }
    notifyListeners();
  }

  /// Downloads and runs [latest]'s installer; the app closes once it starts.
  ///
  /// Only when [canInstall]. Never throws: a failure is
  /// [AppUpdateStatus.installFailed] on screen and a warning in the log.
  ///
  /// A release replaced since the check - the `dev` one is, on every push to
  /// `main` - no longer has the file it named, and the download is a 404.
  /// That is answered by checking again, which offers the build that replaced
  /// it.
  Future<void> install() async {
    final release = _latest;
    if (release == null || !canInstall || busy || _disposed) return;
    _generation++;
    _status = AppUpdateStatus.downloading;
    _progress = null;
    notifyListeners();
    final throttle = ProgressThrottle();
    try {
      await _installer.install(
        release,
        onProgress: (received, total) {
          if (total == null || total <= 0) return;
          final fraction = (received / total).clamp(0.0, 1.0);
          if (!throttle.shouldEmit(fraction) || _disposed) return;
          _progress = fraction;
          notifyListeners();
        },
        onLaunching: () {
          if (_disposed) return;
          _status = AppUpdateStatus.installing;
          _progress = null;
          notifyListeners();
        },
      );
    } on UpdateHandoffException catch (e) {
      // The setup is running and waits for this process; past its minute the
      // Restart Manager closes the app and the update goes ahead. So the
      // screen keeps saying it is installing - which it is - and this is
      // the record of why the app did not close by itself.
      LogService.warn('[AppUpdate] ${release.version}: $e');
    } catch (e, st) {
      if (e is AppHttpException && e.statusCode == 404) {
        LogService.caught(
          '[AppUpdate] ${release.version} is no longer published '
          '(${e.url}); checking again',
        );
        if (_disposed) return;
        _status = AppUpdateStatus.idle;
        _progress = null;
        _latest = null;
        await _check(false);
        return;
      }
      // Warn rather than caught: the user asked for this and it did not
      // happen, and an installer that will not download, verify or start is
      // a fault in a release somebody should look at.
      LogService.warn(
        '[AppUpdate] installing ${release.version} failed: '
        '${LogService.describe(e, st)}',
      );
      if (_disposed) return;
      _status = AppUpdateStatus.installFailed;
      _progress = null;
      notifyListeners();
    }
  }

  @override
  void notifyListeners() {
    if (_disposed) return;
    super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    if (_ownsSettings) _settings.dispose();
    super.dispose();
  }
}
