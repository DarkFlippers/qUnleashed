import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';

import '../build_identity.dart';
import '../flipper_activity.dart';
import '../guarded.dart';
import '../logging.dart';
import '../progress_throttle.dart';
import 'app_version.dart';
import 'release_feed.dart';
import 'settings.dart';
import 'windows_installer.dart';

enum AppUpdateStatus {
  /// No check has finished yet, or the channel just changed and the new one
  /// has not been read.
  idle,

  /// A check the user asked for is running. A background check does not
  /// show itself, so the status line keeps what was last found instead of
  /// flashing "Checking…" every few hours.
  checking,

  /// The channel has nothing newer than this build.
  upToDate,

  /// The channel has a newer build: [AppUpdateController.offer].
  available,

  /// The last check failed. A newer build found before it is still
  /// [AppUpdateController.offer]: a check the user asked
  /// for says it failed, and a background one changes nothing when a newer
  /// build is known.
  checkFailed,

  /// The installer is downloading.
  downloading,

  /// The download is verified and starting, and the app closes once its
  /// update window is up.
  installing,

  /// The download, its check or the installer's start failed, or its
  /// window did not take the update; or the release lists a download that is not
  /// there; or, found at the next
  /// start, the setup ran after the app closed and left this build in place.
  /// [AppUpdateController.offer] is the newest build the last check found,
  /// to try again.
  installFailed,

  /// The check found nothing newer, but could not read every release it
  /// looks at, so it cannot say there is nothing. Most often the `dev`
  /// release, deleted and published again on every push to `main` and
  /// missing for the minutes between - when a check at start lands there,
  /// and when Update finds the build it offered gone and checks again.
  /// Nothing is on offer (#548).
  incomplete,
}

/// Tells the user about a newer build of the app, and on Windows installs it.
///
/// Windows only: the one target with an installer that can replace the
/// running copy, and one where `PushService.isSupported` is false, so the
/// `app_dev` push never arrives either. A check for macOS and Linux would
/// also need the feed to read their file names, which it does not; ADR 0018
/// §8 says why it stops at Windows for now.
///
/// Checks once at [start] and every [interval] after, quietly: a background
/// check shows no progress, and one that fails while a newer build is known
/// keeps offering it and says nothing. A check the user asks for shows its
/// progress, and its failure.
///
/// I/O runs from [start], the timer and the user's taps, never from a build:
/// the screens read the fields below and listen.
class AppUpdateController extends ChangeNotifier {
  AppUpdateController({
    required this._activity,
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

  final FlipperActivity _activity;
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
  /// downloads that do not touch the GitHub API, and one more, for the notes,
  /// until they have been read for the build it found.
  final Duration interval;

  bool _started = false;
  bool _disposed = false;
  Timer? _timer;

  /// Bumped by every check and every channel change. A check whose number is
  /// no longer current finished after something replaced it, and its answer
  /// is for a question nobody is asking any more.
  int _generation = 0;

  AppVersion? _current;
  bool _installed = false;
  AppUpdateChannel _channel = AppUpdateChannel.stable;
  AppUpdateStatus _status = AppUpdateStatus.idle;
  ReleaseCandidate? _latest;
  double? _progress;

  /// The notes last read, under the digest they were read for. A record
  /// with a null text is notes that say nothing or are another release's:
  /// read once and not again.
  ({String digest, String? text})? _notes;

  /// The digest of the notes being read now, so a second read of the same
  /// ones does not start beside it.
  String? _notesReading;

  /// Whether this build checks at all: Windows, and a build CI made. A `local`
  /// build has nothing a published one is newer than. False until [start]
  /// has read the build.
  bool get supported => _current != null;

  /// This build, or null when [supported] is false.
  AppVersion? get current => _current;

  AppUpdateChannel get channel => _channel;

  AppUpdateStatus get status => _status;

  /// The newer build, while it can be acted on: not while an install of it
  /// runs. What the update buttons and the Settings tile ask, so that they
  /// cannot disagree; [latest] still names it while it installs.
  ///
  /// Kept through a failed check and a failed install: it is what is known
  /// about the channel, and [status] is how the last attempt went.
  ReleaseCandidate? get offer => busy ? null : _latest;

  /// The newer build, also while it installs: what the rail badge and the
  /// update prompt are about. No check or channel change replaces it while
  /// [busy]. Null when nothing newer is known - including after a release
  /// went away mid-download, until a check finds the build that replaced it.
  ReleaseCandidate? get latest => _latest;

  /// [latest]'s release notes, as Markdown without the version line and the
  /// link to the whole changelog, once [loadNotes] has read them. Null until
  /// then, and for a release published without notes - every one published
  /// before the app read them - or whose notes could not be read, are another
  /// release's, or say nothing.
  String? get releaseNotes {
    final notes = _notes;
    final digest = _latest?.notesSha256;
    return notes != null && notes.digest == digest ? notes.text : null;
  }

  /// Whether this copy was put here by the setup, as opposed to a portable
  /// one. Meaningful once [supported].
  bool get installed => _installed;

  /// How far the installer's download is, from 0 to 1; null before the size
  /// is known, and whenever nothing is downloading.
  double? get progress =>
      _status == AppUpdateStatus.downloading ? _progress : null;

  /// Whether this copy can replace itself with [offer]: there is one, and
  /// this copy was installed by the setup. Otherwise the release page is
  /// where the newer build is, and [ReleaseCandidate.pageUrl] says which.
  bool get canInstall => _installed && offer != null;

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

  /// What is running now that updating would stop: the app closes for the
  /// setup, and what it is doing with the Flipper ends with it. Read when
  /// Update is pressed; [install] does not ask, the buttons that start it
  /// do while this is not empty.
  List<FlipperWork> get wouldStop => _activity.running;

  /// Checks now, for the user who asked.
  Future<void> checkNow() => _check(false);

  /// Switches channel, remembers it, and checks the new one.
  Future<void> setChannel(AppUpdateChannel channel) async {
    if (!supported || channel == _channel || busy) return;
    _channel = channel;
    _latest = null;
    _status = AppUpdateStatus.idle;
    _generation++;
    notifyListeners();
    await _settings.setChannel(channel);
    await _check(false);
  }

  Future<void> _check(bool quiet) async {
    if (!supported || busy || _disposed) return;
    // A background check never replaces one the user is watching: it would
    // drop the answer they asked for, and its own quiet failure would leave
    // the screen on "Checking…".
    if (quiet && _status == AppUpdateStatus.checking) return;
    final generation = ++_generation;
    final channel = _channel;
    if (!quiet) {
      _status = AppUpdateStatus.checking;
      notifyListeners();
    }
    var answered = false;
    try {
      final read = await _feed.newest(channel);
      if (generation != _generation || _disposed) return;
      // A track that could not be read is no evidence that what it offered
      // went away: the dev release is deleted and published again on every
      // push to `main`, and is missing for the minutes between. A build
      // already found there stays on offer; one that really is gone, Update
      // finds out about, and checks again ([install]).
      final candidate = read.candidate;
      final known = _latest;
      final kept =
          known != null &&
              read.unread.contains(known.track) &&
              (candidate == null || known.version > candidate.version)
          ? known
          : null;
      final found = kept ?? candidate;
      final newer = found != null && found.version > _current! ? found : null;
      if (read.problems.isNotEmpty) {
        // The check still answered, from what it could read. These are what
        // it could not: no dev release at the moment, a checksum line this
        // build does not understand, one track of two that failed. Kept,
        // because the screen shows neither of the last two as what it is - a
        // line it does not understand reads as nothing newer, a failed track
        // at most as "could not be read" - and with the build it still offers
        // from a track it could not read, so that an Update that then finds
        // it gone does not read as a contradiction.
        LogService.caught(
          '[AppUpdate] ${channel.name} channel, ${read.problems.length} '
          'problem(s): ${read.problems.take(3).join(' | ')}'
          '${kept == null ? '' : '; still offering ${kept.version}'}',
        );
      }
      _latest = newer;
      // Nothing newer is an answer only from every track: one that could not
      // be read is silent, not empty.
      _status = newer != null
          ? AppUpdateStatus.available
          : read.unread.isNotEmpty
          ? AppUpdateStatus.incomplete
          : AppUpdateStatus.upToDate;
      answered = true;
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
    // Not awaited: what runs after a check - [start] reporting an update that
    // did not take, [install] deciding a missing file is a failed install -
    // must not wait on a download that only adds to the prompt. And only
    // after a check that answered: one that failed found nothing new, and a
    // read beside it would most likely fail the same way.
    if (answered) {
      unawaited(guarded('[AppUpdate] reading the release notes', loadNotes));
    }
  }

  /// Reads [latest]'s notes into [releaseNotes], unless they have been read
  /// for this build - or given up, when they did not match its digest - or
  /// are being read already, or [latest] lists none.
  ///
  /// Every check that answers runs it, so the notes are usually there before
  /// the prompt opens and it does not grow under the pointer. The prompt runs
  /// it too, for notes the check could not read: the `dev` release is
  /// published before its files finish uploading, so it can list notes that
  /// are not there yet, and the next check is hours away.
  ///
  /// Never throws: the notes are an extra, and without them the prompt is
  /// what it was before there were any.
  Future<void> loadNotes() async {
    final release = _latest;
    final digest = release?.notesSha256;
    if (release == null || digest == null || _disposed) return;
    if (_notes?.digest == digest || _notesReading == digest) return;
    _notesReading = digest;
    try {
      final text = await _feed.readNotes(release);
      // A check while this read ran can have found another build and read
      // its notes, which these must not replace.
      if (_latest?.notesSha256 != digest) return;
      _notes = (digest: digest, text: text);
      notifyListeners();
    } catch (e, st) {
      // Notes that do not hash to the digest never will: the file at that
      // address is usually another release's, which is routine on `dev`,
      // replaced on every push, between a check and the read. So they are
      // given up until a check finds the release that replaced it, rather
      // than read again at every opening of the prompt; a mismatch that
      // repeats for one build across runs is the pipeline uploading the wrong
      // file. Anything else - a 404, the network - is read again by the next
      // check and the next opening.
      final mismatch = e is UpdateIntegrityException;
      // Only while [latest] is still the build they were read for: a check
      // may since have found the next one and read its notes.
      if (mismatch && _latest?.notesSha256 == digest) {
        _notes = (digest: digest, text: null);
      }
      // Kept: the prompt then shows no notes, and nothing on screen says it
      // was meant to.
      LogService.caught(
        '[AppUpdate] reading the notes of ${release.version} failed'
        '${mismatch ? ', given up for this build' : ''}: '
        '${LogService.describe(e, st)}',
      );
    } finally {
      if (_notesReading == digest) _notesReading = null;
    }
  }

  /// Downloads and runs [offer]'s installer; the app closes once its update
  /// window is up. It does not ask first: its callers do, while [wouldStop]
  /// is not empty.
  ///
  /// Only when [canInstall]. Never throws: a failure is
  /// [AppUpdateStatus.installFailed] on screen and a warning in the log.
  ///
  /// A release replaced since the check - the `dev` one is, on every push to
  /// `main` - no longer has the file it named, and the download is a 404.
  /// That is answered by checking again, which offers the build that replaced
  /// it once that is up. Until then it is [AppUpdateStatus.incomplete] if no
  /// other release offers anything newer, or [AppUpdateStatus.checkFailed] if
  /// every read failed outright. A release that still lists the missing file
  /// is a failed install.
  Future<void> install() async {
    final release = offer;
    if (release == null || !canInstall || _disposed) return;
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
          if (!throttle.shouldEmit(fraction)) return;
          _progress = fraction;
          notifyListeners();
        },
        onLaunching: () {
          _status = AppUpdateStatus.installing;
          notifyListeners();
        },
      );
    } on ReleaseGoneException catch (e) {
      LogService.caught(
        '[AppUpdate] ${release.version} is no longer published '
        '(${e.url}); checking again',
      );
      _status = AppUpdateStatus.idle;
      _latest = null;
      await _check(false);
      if (_status == AppUpdateStatus.available &&
          _latest?.download.name == release.download.name) {
        // Checking again found the same file: a release whose upload has not
        // finished, or failed after SHA256SUMS went up. Another try would 404
        // the same way, and a release in that state is somebody's to fix.
        LogService.warn(
          '[AppUpdate] ${release.version}: the release still lists '
          '${release.download.name}, which is a 404 (${e.url})',
        );
        _status = AppUpdateStatus.installFailed;
        notifyListeners();
      }
    } on UpdateHandoffException catch (e) {
      // The update window is up, and its setup waits for this process; past
      // its minute the Restart Manager closes the app and the update goes
      // ahead. So the screen keeps saying it is installing - which it is -
      // and this is the record of why the app did not close by itself.
      LogService.warn('[AppUpdate] ${release.version}: $e');
    } catch (e, st) {
      // Warn rather than caught: the user asked for this and it did not
      // happen, and an installer that will not download, verify or start is
      // a fault in a release somebody should look at.
      LogService.warn(
        '[AppUpdate] installing ${release.version} failed: '
        '${LogService.describe(e, st)}',
      );
      _status = AppUpdateStatus.installFailed;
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
