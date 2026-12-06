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
  /// and this process ends.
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
  /// Install or update, Just run, Cancel.
  choose,

  /// The setup is running.
  installing,

  /// The setup finished and the installed copy is there to open.
  ready,

  /// The setup failed: [WindowsSetupController.exitCode] and
  /// [WindowsSetupController.logTail] say how.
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
  /// to update it rather than to install.
  final bool isUpdate;

  InstalledCopy? _installed;
  SetupStep _step = SetupStep.choose;
  int? _exitCode;
  String? _logTail;
  bool _leaving = false;

  /// The installed copy: the one found at the start, then the one the setup
  /// made.
  InstalledCopy? get installed => _installed;

  SetupStep get step => _step;

  /// The setup's exit code when it failed with one; null when it did not
  /// start, or finished and no installed copy could be found.
  int? get exitCode => _exitCode;

  /// The end of the setup's log, after it failed.
  String? get logTail => _logTail;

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
    _step = SetupStep.installing;
    _exitCode = null;
    _logTail = null;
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
      await _fail('the setup did not run: ${LogService.describe(e, st)}');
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
        'the setup finished, but its uninstall entry could not be read: '
        '${LogService.describe(e, st)}',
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

  Future<void> _fail(String why, {int? exitCode}) async {
    final tail = await WindowsInstaller.logTail(File(_logPath));
    // Warn: the user asked for an install and has none, and the setup's own
    // log is the only account of why.
    LogService.warn('[Setup] installing failed: $why; $logName ends:\n$tail');
    _exitCode = exitCode;
    _logTail = tail;
    _step = SetupStep.failed;
    notifyListeners();
  }

  /// Starts the installed copy and ends this process.
  ///
  /// When the copy will not start, the window stays as it was and the reason
  /// is logged: the Start menu entry is still there to try.
  Future<void> openInstalled() async {
    final copy = _installed;
    if (_step != SetupStep.ready || copy == null || _leaving) return;
    // Before the start, so a second click while it is under way starts no
    // second copy; given back when it fails, so Open can be tried again.
    _leaving = true;
    try {
      await _start(copy.executable, const []);
    } catch (e, st) {
      _leaving = false;
      LogService.warn(
        '[Setup] starting ${copy.executable} failed: '
        '${LogService.describe(e, st)}',
      );
      return;
    }
    await _quit();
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
      // The window is still this one: its buttons work again, and the
      // caller's `guarded` names what failed.
      _leaving = false;
      rethrow;
    }
  }

  /// Closes the window, and with it this process.
  Future<void> cancel() async {
    if (_leaving) return;
    _leaving = true;
    await _quit();
  }
}
