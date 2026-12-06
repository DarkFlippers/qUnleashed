import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../components/path.dart';
import '../app_update/app_version.dart';
import '../app_update/windows_installer.dart';
import '../logging.dart';
import 'installed_copy.dart';
import 'switches.dart';

/// Whether the one Windows download, once [WindowsSetupController.offersSetup]
/// says it is that download, starts the [installed] copy instead of opening
/// its window: when that copy is [current] - this build's version - or newer.
/// When it will not start, the window opens all the same and offers to
/// install this version over it
/// ([WindowsSetupController.installedWillNotStart]).
///
/// A copy or a build whose version is unknown - a local build has none - is
/// offered the update rather than handed over to: an update over the same
/// version is a repair, and never loses anything.
bool opensInstalled({
  required InstalledCopy installed,
  required AppVersion? current,
}) {
  final installedVersion = installed.version;
  return current != null &&
      installedVersion != null &&
      !(current > installedVersion);
}

/// Where the setup window is.
enum SetupStep {
  /// Install, Update or Reinstall; Just run, Cancel.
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
    this.installedWillNotStart,
    this.update,
    Future<InstalledCopy?> Function()? readInstalled,
    RunToExit? run,
    StartDetached? start,
  }) : _directory = File(executablePath).parent.path,
       _installed = installed,
       isUpdate = installed != null || update != null,
       _step = update == null ? SetupStep.choose : SetupStep.installing,
       _readInstalled = readInstalled ?? InstalledCopy.read,
       _run = run ?? _defaultRun,
       _start = start ?? startDetached;

  /// The setup's file name beside the executable, as `launcher.cs` and
  /// `windows.ps1` put it there.
  static const String setupFileName = 'setup.exe';

  /// Left beside the executable once "Just run" is chosen, so this download
  /// starts the app straight away from then on. Beside the executable rather
  /// than in the settings, so the next download asks again.
  static const String justRunMarkerName = '.qunleashed-just-run';

  /// The setup's log, beside it: the name the app's own update gives it.
  static const String logName = WindowsInstaller.setupLogName;

  /// Whether [executablePath] was unpacked by the download - which puts its
  /// setup beside it, and nothing else does - and "Just run" has not been
  /// chosen for that download. False for an installed copy and for
  /// `flutter run`, which start the app as always.
  ///
  /// An installed copy is ruled out by its marker as well as by having no
  /// setup: one that found a setup beside itself would find itself installed,
  /// at its own version, and hand over to itself for ever.
  static Future<bool> offersSetup(String executablePath) async {
    final dir = File(executablePath).parent.path;
    Future<bool> has(String name) => File(pathJoin([dir, name])).exists();
    return await has(setupFileName) &&
        !await has(justRunMarkerName) &&
        !await has(WindowsInstaller.markerName);
  }

  static Future<int> _defaultRun(String executable, List<String> args) async =>
      (await Process.run(executable, args)).exitCode;

  final String _directory;
  final Future<void> Function() _onJustRun;
  final Future<void> Function() _quit;
  final Future<InstalledCopy?> Function() _readInstalled;
  final RunToExit _run;
  final StartDetached _start;

  /// Whether a copy was installed when the window opened, so the choice is
  /// to update it rather than to install - or to reinstall it, when
  /// [installedWillNotStart]; or the app's own update started it, [update].
  final bool isUpdate;

  /// What the app's own update asked for, when it started this window; null
  /// for a double-click.
  final AppUpdateRequest? update;

  /// Why the installed copy, which this download would otherwise have
  /// opened, will not start: a file it needs is missing
  /// ([InstalledCopy.whyNotWhole]), or the system's error from starting it.
  /// The window then offers to install this version over it, whichever is
  /// newer. Null otherwise.
  final String? installedWillNotStart;

  InstalledCopy? _installed;
  SetupStep _step;
  bool _updateStarted = false;
  int? _exitCode;
  String? _logTail;
  String? _error;
  bool _leaving = false;

  /// Closed while the setup ran: the window closes once it has reported -
  /// except after the app's own update failed ([_fail]).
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
  /// missing a file is [missingFile] instead. Null for a
  /// setup that stopped with an [exitCode], or finished and left no copy -
  /// its log says more.
  String? get error => _error;

  /// [InstalledCopy.whyNotWhole]'s line naming what the installed copy is
  /// missing, when Open found it not whole: the step is then
  /// [SetupStep.failed], for
  /// Retry to install it again - Open, or its Start menu entry, would find
  /// the same.
  String? get missingFile => _missingFile;
  String? _missingFile;

  /// Whether a close pressed while the setup ran is still pending: the
  /// window closes once the setup has finished, and says so. Cleared when the
  /// app's own update fails, which stays on screen instead ([_fail]).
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
  /// through.
  Future<void> install() async {
    if (!_choosing) return;
    final request = update;
    await (request == null ? _runSetup() : _runUpdate(request));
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
    final notTaken = await _take(File(request.ready));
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
    if (_closeWhenInstalled) await cancel();
  }

  /// Deletes [ready]: null once this did, otherwise why not. Tried again for
  /// a moment while it is there but held, as a scanner reading a file this
  /// fresh can.
  static Future<String?> _take(File ready) async {
    for (var tries = 0; ; tries++) {
      try {
        await ready.delete();
        return null;
      } on FileSystemException catch (e) {
        if (!await ready.exists()) return 'the app had stopped waiting';
        if (tries >= 20) return '$e';
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  /// Runs the setup with [switches] and waits: its exit code, or null when it
  /// did not run, which the window then shows.
  Future<int?> _setupExitCode(List<String> switches) async {
    _setupClock
      ..reset()
      ..start();
    _step = SetupStep.installing;
    _exitCode = null;
    _logTail = null;
    _error = null;
    _missingFile = null;
    notifyListeners();
    try {
      return await _run(pathJoin([_directory, setupFileName]), switches);
    } catch (e, st) {
      await _fail('the setup did not run', error: e, stackTrace: st);
      return null;
    }
  }

  /// Closes once the setup went through: it has started the new version.
  /// One that failed is shown, with Close and Retry. It may also have
  /// started the copy still installed, which then says the update did not
  /// take - but not when it failed before its own code ran, nor after a
  /// Retry, when that copy has read the note already: this window is then
  /// all the user has.
  Future<void> _runUpdate(AppUpdateRequest request) async {
    final code = await _setupExitCode(request.setupSwitches);
    if (code == null) return;
    if (code != 0) {
      await _fail('the setup exited with $code', exitCode: code);
      return;
    }
    if (_leaving) return;
    _leaving = true;
    await _quit();
  }

  Future<void> _runSetup() async {
    final code = await _setupExitCode([
      '/VERYSILENT',
      '/SUPPRESSMSGBOXES',
      '/NORESTART',
      '/CLOSEAPPLICATIONS',
      '/LOG=$_logPath',
    ]);
    if (code == null) return;
    if (code != 0) {
      await _fail('the setup exited with $code', exitCode: code);
      return;
    }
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
    // The app's own update closed the app for this, and a setup that failed
    // before its own code ran starts nothing again: a close asked for while
    // it ran would leave nothing on screen, so the failure stays instead.
    if (update != null) _closeWhenInstalled = false;
    notifyListeners();
  }

  /// Starts the installed copy and ends this process.
  ///
  /// When Windows will not start it, the window stays, says so in [error]
  /// and points at the Start menu entry, and Open can be tried again. When a
  /// file it needs is missing, the setup failed after all: [missingFile].
  Future<void> openInstalled() async {
    final copy = _installed;
    if (_step != SetupStep.ready || copy == null || _leaving) return;
    // Before the start, so a second click while it is under way starts no
    // second copy; given back when it fails, so the window works again: Open
    // on Ready, or Retry on the failed step a missing file moves it to.
    _leaving = true;
    _error = null;
    notifyListeners();
    try {
      await copy.start(_start);
    } on InstalledCopyNotWhole catch (e) {
      // Warn, as for any failure below: the user installed and has no copy
      // that runs.
      LogService.warn('[Setup] the installed copy is not whole: $e');
      _leaving = false;
      _missingFile = e.why;
      _step = SetupStep.failed;
      notifyListeners();
      return;
    } catch (e, st) {
      LogService.warn(
        '[Setup] starting ${copy.executable} failed: '
        '${LogService.describe(e, st)}',
      );
      _leaving = false;
      _error = '$e';
      notifyListeners();
      return;
    }
    await _quit();
  }

  /// Remembers the choice for this download, then hands over to the app.
  ///
  /// Not for the app's own update, whose download is unpacked for that once
  /// and removed when this process ends.
  Future<void> justRun() async {
    if (!_choosing || update != null) return;
    _leaving = true;
    try {
      await File(pathJoin([_directory, justRunMarkerName])).writeAsString('');
    } on FileSystemException catch (e) {
      // The app still runs; the download only asks again next time.
      LogService.caught('[Setup] could not remember "Just run": $e');
    }
    try {
      await _onJustRun();
    } catch (_) {
      // Its buttons work again, and the caller's `guarded` names what failed.
      // The choice stays remembered, and when the app's window was already up
      // when it failed, the app is what is on screen.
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
