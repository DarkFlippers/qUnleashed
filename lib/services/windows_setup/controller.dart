import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../components/path.dart';
import '../app_update/app_version.dart';
import '../app_update/windows_installer.dart';
import '../logging.dart';
import 'installed_copy.dart';

/// What the one Windows download does before the app, once
/// [WindowsSetupController.offersSetup] says it is that download.
enum SetupLaunch {
  /// Nothing is installed: Install, Just run or Cancel.
  install,

  /// A copy is installed that is older, or whose version - or this build's -
  /// cannot be read: Update, Just run or Cancel.
  update,

  /// The installed copy is this version or newer, so that one starts instead
  /// and this process ends. When it will not start, the window opens instead
  /// and offers to install this version over it
  /// ([WindowsSetupController.installedWillNotStart]).
  openInstalled,
}

/// Which [SetupLaunch] applies, given the [installed] copy and [current],
/// this build's version. A copy or a build whose version is unknown - a local
/// build has none - is offered the update rather than handed over to: an
/// update over the same version is a repair, and never loses anything.
SetupLaunch decideSetupLaunch({
  required InstalledCopy? installed,
  required AppVersion? current,
}) {
  if (installed == null) return SetupLaunch.install;
  final installedVersion = installed.version;
  if (current != null &&
      installedVersion != null &&
      !(current > installedVersion)) {
    return SetupLaunch.openInstalled;
  }
  return SetupLaunch.update;
}

/// Where the setup window is.
enum SetupStep {
  /// Install, Update or Reinstall; Just run, Cancel.
  choose,

  /// The setup is running.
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
class WindowsSetupController extends ChangeNotifier {
  WindowsSetupController({
    required String executablePath,
    required InstalledCopy? installed,
    required this._onJustRun,
    required this._quit,
    this.installedWillNotStart,
    Future<InstalledCopy?> Function()? readInstalled,
    RunToExit? run,
    StartDetached? start,
  }) : _directory = File(executablePath).parent.path,
       _installed = installed,
       isUpdate = installed != null,
       _readInstalled = readInstalled ?? InstalledCopy.read,
       _run = run ?? _defaultRun,
       _start = start ?? _defaultStart;

  /// The setup's file name beside the executable, as `launcher.cs` and
  /// `windows.ps1` put it there.
  static const String setupFileName = 'setup.exe';

  /// Left beside the executable once "Just run" is chosen, so this download
  /// starts the app straight away from then on. Beside the executable rather
  /// than in the settings, so the next download asks again.
  static const String justRunMarkerName = '.qunleashed-just-run';

  /// The setup's log, beside it.
  static const String logName = 'setup.log';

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

  static Future<void> _defaultStart(String executable, List<String> args) =>
      Process.start(executable, args, mode: ProcessStartMode.detached);

  final String _directory;
  final Future<void> Function() _onJustRun;
  final Future<void> Function() _quit;
  final Future<InstalledCopy?> Function() _readInstalled;
  final RunToExit _run;
  final StartDetached _start;

  /// Whether a copy was installed when the window opened, so the choice is
  /// to update it rather than to install - or to reinstall it, when
  /// [installedWillNotStart].
  final bool isUpdate;

  /// Why the installed copy, which this download would otherwise have
  /// opened, will not start: a file it needs is missing
  /// ([InstalledCopy.whyNotWhole]), or the system's error from starting it.
  /// The window then offers to install this version over it, whichever is
  /// newer. Null otherwise.
  final String? installedWillNotStart;

  InstalledCopy? _installed;
  SetupStep _step = SetupStep.choose;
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

  /// Whether the title bar's close was pressed while the setup ran: the
  /// window closes once it has finished, and says so.
  bool get closesWhenInstalled => _closeWhenInstalled;

  String get _logPath => pathJoin([_directory, logName]);

  /// Where Install and Just run are offered.
  bool get _choosing =>
      !_leaving && (_step == SetupStep.choose || _step == SetupStep.failed);

  /// Runs the setup silently, and waits.
  ///
  /// `/CLOSEAPPLICATIONS` because an update has to replace files an installed
  /// copy may hold open: the Restart Manager closes it, which the window says
  /// beforehand. No `/WAITPID` and no `/RELAUNCH` - those are for the app's
  /// own update, where the app is the one being replaced.
  Future<void> install() async {
    if (!_choosing) return;
    await _runSetup();
    if (_closeWhenInstalled) await cancel();
  }

  Future<void> _runSetup() async {
    _setupClock
      ..reset()
      ..start();
    _step = SetupStep.installing;
    _exitCode = null;
    _logTail = null;
    _error = null;
    _missingFile = null;
    notifyListeners();
    final int code;
    try {
      code = await _run(pathJoin([_directory, setupFileName]), [
        '/VERYSILENT',
        '/SUPPRESSMSGBOXES',
        '/NORESTART',
        '/CLOSEAPPLICATIONS',
        '/LOG=$_logPath',
      ]);
    } catch (e, st) {
      await _fail('the setup did not run', error: e, stackTrace: st);
      return;
    }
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
    String? missing;
    String? error;
    String? detail;
    try {
      // Checked here, not assumed from the setup's success: whatever took the
      // snapshot away before can take it again, and a copy without it exits
      // with no window after this one has gone.
      missing = await copy.whyNotWhole();
      if (missing == null) await _start(copy.executable, const []);
    } catch (e, st) {
      error = '$e';
      detail = LogService.describe(e, st);
    }
    if (missing == null && error == null) {
      await _quit();
      return;
    }
    _leaving = false;
    // Warn: the user installed and has no copy that runs.
    LogService.warn(
      missing != null
          ? '[Setup] the installed copy is not whole: $missing'
          : '[Setup] starting ${copy.executable} failed: $detail',
    );
    if (missing != null) {
      _missingFile = missing;
      _step = SetupStep.failed;
    } else {
      _error = error;
    }
    notifyListeners();
  }

  /// Remembers the choice for this download, then hands over to the app.
  Future<void> justRun() async {
    if (!_choosing) return;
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
  /// ([closesWhenInstalled]). A second closes all the same: a setup that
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
