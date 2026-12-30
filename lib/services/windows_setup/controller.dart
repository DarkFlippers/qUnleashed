import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../components/path.dart';
import '../app_update/app_version.dart';
import '../app_update/windows_installer.dart';
import '../logging.dart';
import 'installed_copy.dart';
import 'switches.dart';

/// What the download's window offers, from what it found installed.
enum SetupOffer {
  /// Nothing is installed: Install.
  install,

  /// An older copy, or one whose version cannot be compared: Update.
  update,

  /// This version or a newer one: Open it, or Reinstall this version over
  /// it.
  reinstall,

  /// The installed copy will not start
  /// ([WindowsSetupController.installedWillNotStart]): Reinstall this
  /// version over it, whichever is newer.
  repair,
}

/// What the download offers for the [installed] copy, against [current] -
/// this build's version - before anything says it will not start: Install
/// for none, Reinstall for this version or a newer one, Update otherwise.
///
/// A copy or a build whose version is unknown - a local build has none - is
/// offered the update: over the same version that reinstalls it, and keeps
/// the user's files and settings.
SetupOffer offerFor({
  required InstalledCopy? installed,
  required AppVersion? current,
}) {
  if (installed == null) return SetupOffer.install;
  final installedVersion = installed.version;
  return current != null &&
          installedVersion != null &&
          !(current > installedVersion)
      ? SetupOffer.reinstall
      : SetupOffer.update;
}

/// Where the setup window is.
enum SetupStep {
  /// Install, Update or Reinstall - with Open beside Reinstall for a copy of
  /// this version or a newer one, until it turns out not to start
  /// ([WindowsSetupController.offersOpen]); Just run, Cancel
  /// ([WindowsSetupController.offer]).
  choose,

  /// The setup is running - or, for the app's own update, about to.
  installing,

  /// The setup finished and the installed copy is there to open.
  ready,

  /// The install failed: [WindowsSetupController.exitCode] and
  /// [WindowsSetupController.logTail] say how when the setup ran,
  /// [WindowsSetupController.error] when it did not run or what it did could
  /// not be read, and [WindowsSetupController.missingFile] when it reported
  /// success but Open found the copy missing a file.
  failed,
}

/// Runs [executable] and completes with its exit code once it has exited.
typedef RunToExit = Future<int> Function(
  String executable,
  List<String> arguments,
);

/// The setup window's state, and what its buttons do.
///
/// The download unpacks the app with its setup beside it, as
/// [setupFileName]. Install runs that setup silently and waits for it, which
/// takes seconds; it is the same setup the download hands its switches to,
/// so the result is the copy an update or winget would have made.
///
/// The app's own update starts the download with an [update]: the window
/// then opens at [SetupStep.installing], [startUpdate] takes the update from
/// the app and runs the setup as the app asked, and the window closes once
/// the setup has installed and started the new version. A setup that fails
/// is shown with Close and Retry - not Just run, since the copy this window
/// runs from goes when it closes.
class WindowsSetupController extends ChangeNotifier {
  WindowsSetupController({
    required String executablePath,
    required InstalledCopy? installed,
    required this._onJustRun,
    required this._quit,
    // Required although it may be null: left out, every installed copy would
    // be offered the update, and Open would quietly never appear.
    required AppVersion? version,
    this.update,
    Future<InstalledCopy?> Function()? readInstalled,
    RunToExit? run,
    StartDetached? start,
  }) : _directory = File(executablePath).parent.path,
       _installed = installed,
       _found = offerFor(installed: installed, current: version),
       newerInstalled = _isNewer(installed, version),
       _step = update == null ? SetupStep.choose : SetupStep.installing,
       _readInstalled = readInstalled ?? InstalledCopy.read,
       _run = run ?? _defaultRun,
       _start = start ?? startDetached;

  /// The setup's file name beside the executable, as `launcher.cs` and
  /// `windows.ps1` put it there. Not `setup.exe`, which Windows shims to load
  /// DLLs such as `version.dll` unsafely (#863).
  static const String setupFileName = 'qunleashed_setup.exe';

  /// The setup's log, beside it: the name the app's own update gives it.
  static const String logName = WindowsInstaller.setupLogName;

  /// Whether [executablePath] was unpacked by the download - which puts its
  /// setup beside it, and nothing else does. False for an installed copy and
  /// for `flutter run`, which start the app as always.
  ///
  /// True on every start of the download, "Just run" chosen before or not,
  /// unless something keeps taking the setup away: the app then starts without
  /// the choice. The download is the installer, and whoever starts it is
  /// choosing. Remembering it left
  /// that download no way to install - ADR 0018 §9 has why (#581).
  ///
  /// An installed copy is ruled out by its marker as well as by having no
  /// setup: one that found a setup beside itself would find itself installed,
  /// at its own version, and ask on every start - its Open starting only
  /// itself, into the same window again.
  static Future<bool> offersSetup(String executablePath) async {
    final dir = File(executablePath).parent.path;
    Future<bool> has(String name) => File(pathJoin([dir, name])).exists();
    return await has(setupFileName) && !await has(WindowsInstaller.markerName);
  }

  static Future<int> _defaultRun(String executable, List<String> args) async =>
      (await Process.run(executable, args)).exitCode;

  final String _directory;

  /// Null for the app's own update, which offers no "Just run".
  final Future<void> Function()? _onJustRun;
  final Future<void> Function() _quit;
  final Future<InstalledCopy?> Function() _readInstalled;
  final RunToExit _run;
  final StartDetached _start;

  /// What the window offers for the copy found installed when it opened -
  /// [SetupOffer.repair] once [installedWillNotStart] says why it will not
  /// start. Meaningless for the app's own update, [update], which offers no
  /// choice: [isUpdate] looks at [update] first.
  SetupOffer get offer => _willNotStart == null ? _found : SetupOffer.repair;
  final SetupOffer _found;

  /// Whether the copy found installed is newer than this download, which
  /// [SetupOffer.reinstall] would then replace with an older version.
  final bool newerInstalled;

  static bool _isNewer(InstalledCopy? installed, AppVersion? version) {
    final installedVersion = installed?.version;
    return version != null &&
        installedVersion != null &&
        installedVersion > version;
  }

  /// Whether the window calls the setup it runs an update - Updating rather
  /// than Installing: the app's own [update], or [SetupOffer.update]. A
  /// reinstall or a repair replaces the installed copy too, but with the same
  /// version or an older one, which is no update.
  bool get isUpdate => update != null || offer == SetupOffer.update;

  /// What the app's own update asked for, when it started this window; null
  /// for a double-click.
  final AppUpdateRequest? update;

  /// Why the installed copy will not start: a file it needs is missing
  /// ([InstalledCopy.whyNotWhole]), found by [checkInstalled] or when
  /// [openInstalled] tried it from the choice, or the system's error from
  /// starting it there. The window then offers to install this version over
  /// it, whichever is newer ([SetupOffer.repair]). Null otherwise.
  String? get installedWillNotStart => _willNotStart;
  String? _willNotStart;

  /// Before the window shows: whether a copy the choice offers to open is
  /// missing a file it needs, so the window offers the repair rather than an
  /// Open that would fail. A copy Windows refuses is found when Open is
  /// pressed. Any other copy is offered Update, whose setup writes every
  /// file again.
  Future<void> checkInstalled() async {
    final copy = _installed;
    if (copy == null || !offersOpen) return;
    final why = await copy.whyNotWhole();
    if (why == null) return;
    // Warn: the installed copy will not start, from here or from its Start
    // menu entry. This download can reinstall it.
    LogService.warn(
      '[Setup] the installed copy will not start, offering to reinstall it: '
      '$why',
    );
    _willNotStart = why;
    notifyListeners();
  }

  InstalledCopy? _installed;
  SetupStep _step;
  bool _updateStarted = false;
  int? _exitCode;
  String? _logTail;
  String? _error;
  bool _leaving = false;

  /// Closed while the setup ran: the window closes once it has reported.
  bool _closeWhenInstalled = false;

  /// How long the setup has run, for a close that would not wait for it.
  final Stopwatch _setupClock = Stopwatch();

  /// The installed copy: the one found at the start, then the one the setup
  /// made.
  InstalledCopy? get installed => _installed;

  SetupStep get step => _step;

  /// The setup's exit code when it failed with one; null when it did not
  /// start, finished and no installed copy could be found, or finished and
  /// left a copy missing a file ([missingFile]).
  int? get exitCode => _exitCode;

  /// The end of the setup's log, after the setup failed or finished and left
  /// no copy.
  String? get logTail => _logTail;

  /// Why the last step failed, as the system put it: a setup that did not
  /// run, or whose uninstall entry could not be read afterwards; or, on
  /// [SetupStep.ready], an installed copy Windows would not start. A copy
  /// missing a file is [missingFile] instead; from the choice, both are
  /// [installedWillNotStart]. Null for a setup that stopped with an
  /// [exitCode], or finished and left no copy - its log says more.
  String? get error => _error;

  /// [InstalledCopy.whyNotWhole]'s line naming what the installed copy is
  /// missing, when Open on [SetupStep.ready] found the copy the setup made
  /// not whole: the step is then [SetupStep.failed], for Retry to install it
  /// again - Open, or its Start menu entry, would find the same. A copy found
  /// installed that Open on the choice finds not whole is
  /// [installedWillNotStart] instead.
  String? get missingFile => _missingFile;
  String? _missingFile;

  /// Whether the title bar's close was pressed while the setup ran: the
  /// window closes once it has finished, and says so - except after the
  /// app's own update failed, which stays on screen ([install]).
  bool get closesWhenInstalled => _closeWhenInstalled;

  /// Where the app's own update reads it back, for one; beside the setup
  /// otherwise.
  String get _logPath => update?.log ?? pathJoin([_directory, logName]);

  /// Where Install and Just run are offered.
  bool get _choosing =>
      !_leaving && (_step == SetupStep.choose || _step == SetupStep.failed);

  /// Runs the setup silently, and waits.
  ///
  /// `/CLOSEAPPLICATIONS` because an update has to replace files an installed
  /// copy may hold open: the Restart Manager closes it, which the window says
  /// beforehand. No `/WAITPID` and no `/RELAUNCH` - those are for the app's
  /// own update, where the app is the one being replaced.
  ///
  /// With an [update] this is Retry, after its setup failed: it runs
  /// [AppUpdateRequest.setupSwitches] again, and closes once that went
  /// through - and only then, a close pressed meanwhile or not: the app has
  /// closed for the update, and a setup that failed before its own code ran
  /// starts nothing again, so the failure stays on screen.
  Future<void> install() async {
    if (!_choosing) return;
    final request = update;
    if (request != null) return _runUpdate(request);
    await _runSetup();
    if (_closeWhenInstalled) await cancel();
  }

  /// The app's own update, once this window is on screen: takes it from the
  /// app, which then closes, and runs the setup. Once, and only with an
  /// [update].
  ///
  /// Taking it is deleting [AppUpdateRequest.ready]'s file, which the app
  /// deletes itself when it gives up waiting. Whichever is first has the
  /// update, so when the file is gone - or cannot be deleted, and the app may
  /// yet - this window closes without installing: the app is still open, and
  /// says the update failed.
  Future<void> startUpdate() async {
    final request = update;
    if (request == null || _updateStarted) return;
    _updateStarted = true;
    String? notTaken;
    try {
      if (!await takeReadyFile(File(request.ready))) {
        notTaken = 'the app had stopped waiting';
      }
    } on FileSystemException catch (e) {
      notTaken = '$e';
    }
    if (notTaken != null) {
      // Caught: the app reports the failed update, on screen and in the log;
      // this is the record that the window came, and too late.
      LogService.caught(
        '[Setup] the update window could not take the update from the app, '
        'so it closes without installing: $notTaken',
      );
      _leaving = true;
      await _quit();
      return;
    }
    await _runUpdate(request);
  }

  /// Runs the setup with [switches] and waits: whether it went through. One
  /// that did not run, or exited with a failure, is on screen as
  /// [SetupStep.failed].
  Future<bool> _setupWentThrough(List<String> switches) async {
    _setupClock
      ..reset()
      ..start();
    _step = SetupStep.installing;
    _exitCode = null;
    _logTail = null;
    _error = null;
    _missingFile = null;
    _closeWhenInstalled = false;
    notifyListeners();
    final int code;
    try {
      code = await _run(pathJoin([_directory, setupFileName]), switches);
    } catch (e, st) {
      await _fail('the setup did not run', error: e, stackTrace: st);
      return false;
    }
    if (code == 0) return true;
    await _fail('the setup exited with $code', exitCode: code);
    return false;
  }

  /// Closes once the setup went through: it has started the new version.
  /// One that failed is shown, with Close and Retry. It may also have
  /// started the copy still installed, which then says the update did not
  /// take - but not when it failed before its own code ran, nor after a
  /// Retry, when that copy has read the note already: this window is then
  /// all the user has.
  Future<void> _runUpdate(AppUpdateRequest request) async {
    if (!await _setupWentThrough(request.setupSwitches) || _leaving) return;
    _leaving = true;
    await _quit();
  }

  Future<void> _runSetup() async {
    if (!await _setupWentThrough(silentSetupSwitches(_logPath))) return;
    final InstalledCopy? copy;
    try {
      copy = await _readInstalled();
    } catch (e, st) {
      await _fail(
        'the setup finished, but its uninstall entry could not be read',
        error: e,
        stackTrace: st,
      );
      return;
    }
    if (copy == null) {
      await _fail('the setup finished, but no installed copy was found');
      return;
    }
    _installed = copy;
    _step = SetupStep.ready;
    notifyListeners();
  }

  /// [error] is what the window shows in place of the log, which for a setup
  /// that did not run is not this run's, and for an entry that could not be
  /// read ends in the setup's success.
  Future<void> _fail(
    String why, {
    int? exitCode,
    Object? error,
    StackTrace? stackTrace,
  }) async {
    final tail = await WindowsInstaller.logTail(File(_logPath));
    final cause = error == null
        ? ''
        : ': ${LogService.describe(error, stackTrace ?? StackTrace.empty)}';
    // Warn: the user asked for an install and has none. The error, when
    // there is one, says why; otherwise the setup's own log is the only
    // account.
    LogService.warn(
      '[Setup] installing failed: $why$cause; $logName ends:\n$tail',
    );
    _exitCode = exitCode;
    _logTail = tail;
    _error = error?.toString();
    _step = SetupStep.failed;
    notifyListeners();
  }

  /// Whether Open is offered on the choice: for a copy of this version or a
  /// newer one, until it turned out not to start. The app's own update never
  /// reaches the choice.
  bool get offersOpen =>
      _step == SetupStep.choose && offer == SetupOffer.reinstall;

  /// Starts the installed copy and ends this process: the one the setup
  /// made, on [SetupStep.ready], or the one found installed, where the
  /// choice offers it ([offersOpen]).
  ///
  /// On Ready, when Windows will not start it, the window stays, says so in
  /// [error] and points at the Start menu entry, and Open can be tried again.
  /// When a file it needs is missing, the setup failed after all:
  /// [missingFile]. From the choice, either is [installedWillNotStart], and
  /// the choice becomes [SetupOffer.repair]: nothing this window did broke
  /// that copy, and installing over it is what can mend it.
  Future<void> openInstalled() async {
    final copy = _installed;
    if (copy == null || _leaving) return;
    final fromChoice = offersOpen;
    if (_step != SetupStep.ready && !fromChoice) return;
    // Before the start, so a second click while it is under way starts no
    // second copy; given back when it fails, so the window works again: Open
    // on Ready, Retry on the failed step a missing file moves it to, or
    // Reinstall on the choice.
    _leaving = true;
    _error = null;
    notifyListeners();
    try {
      await copy.start(_start);
    } on InstalledCopyNotWhole catch (e) {
      // Warn, as for any failure below: the user has an installed copy that
      // does not run.
      LogService.warn('[Setup] the installed copy is not whole: $e');
      _leaving = false;
      if (fromChoice) {
        _willNotStart = e.why;
      } else {
        _missingFile = e.why;
        _step = SetupStep.failed;
      }
      notifyListeners();
      return;
    } catch (e, st) {
      LogService.warn(
        '[Setup] starting ${copy.executable} failed: '
        '${LogService.describe(e, st)}',
      );
      _leaving = false;
      if (fromChoice) {
        _willNotStart = '$e';
      } else {
        _error = '$e';
      }
      notifyListeners();
      return;
    }
    await _quit();
  }

  /// Hands over to the app, for this start only: the next start of the
  /// download goes through the choice again ([offersSetup]).
  ///
  /// Not for the app's own update, whose download is unpacked for that once
  /// and removed when this process ends.
  Future<void> justRun() async {
    final onJustRun = _onJustRun;
    if (!_choosing || update != null || onJustRun == null) return;
    _leaving = true;
    try {
      await onJustRun();
    } catch (_) {
      // Its buttons work again, and the caller's `guarded` names what failed.
      // When the app's window was already up when it failed, the app is what
      // is on screen.
      _leaving = false;
      rethrow;
    }
  }

  /// Closes the window, and with it this process.
  ///
  /// While the setup runs - the window has no button then, but the title bar
  /// has its own - a first press waits until the setup has finished and its
  /// outcome has been reported, which closing now would lose
  /// ([closesWhenInstalled]) - and when the app's own update failed, the
  /// window stays to show it. A second closes all the same: a setup that
  /// never ends must not hold the window with it.
  Future<void> cancel() async {
    if (_leaving) return;
    if (_step == SetupStep.installing && !_closeWhenInstalled) {
      _closeWhenInstalled = true;
      notifyListeners();
      return;
    }
    _leaving = true;
    if (_step == SetupStep.installing) {
      // Warn: the user gave up on a setup still running, likely one that
      // hung, and how it ends goes unreported - so where it had got to, from
      // its log, and for how long, which tells a hang from a double click.
      final tail = await WindowsInstaller.logTail(File(_logPath));
      LogService.warn(
        '[Setup] closed while the setup was still running, '
        '${_setupClock.elapsed.inSeconds} s in; $logName ends:\n$tail',
      );
    }
    await _quit();
  }
}
