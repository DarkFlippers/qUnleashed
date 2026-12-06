/// What the app's own update starts its window with ([AppUpdateRequest]),
/// and the two parts of it the uninstall window shares ([readySwitch],
/// [switchValue]); the uninstall's own switches are in `uninstall.dart`.
/// Also what the setup is run with, silently ([silentSetupSwitches]).
library;

import 'dart:io';

/// `--ready=<file>`: the file to delete once the window is up. Whoever
/// asked for the window made the file and waits for it to go: the
/// uninstaller, which then ends rather than uninstalling by itself, and the
/// app, which then closes for its update. Either gives up by deleting it
/// first, so a window that finds it gone closes again - and the uninstaller
/// then uninstalls by itself, so a copy too broken to open the window can
/// still be removed. `ReadySwitch` in qunleashed.iss and in launcher.cs,
/// held by tests.
const String readySwitch = '--ready';

/// Deletes an update's [readySwitch] file, which is how the app and its
/// update window each take the update from the other: true when this
/// deleted it, false when it was gone already - the other side had it.
///
/// Tried again for a moment while it is there but held, as a scanner
/// reading a file this fresh can; held past that, throws the delete's
/// [FileSystemException]. Both sides take it this way, so neither holds on
/// longer than the other.
Future<bool> takeReadyFile(File ready) async {
  for (var tries = 0; ; tries++) {
    try {
      await ready.delete();
      return true;
    } on FileSystemException {
      if (!await ready.exists()) return false;
      if (tries >= 20) rethrow;
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

/// The setup's switches for a silent install that closes a copy in its way
/// and logs to [log]: what the window installs with, and what the app's own
/// update adds its own to ([AppUpdateRequest.setupSwitches]).
List<String> silentSetupSwitches(String log) => [
  '/VERYSILENT',
  '/SUPPRESSMSGBOXES',
  '/NORESTART',
  '/CLOSEAPPLICATIONS',
  '/LOG=$log',
];

/// The value of `<name>=<value>` in [args], or null when there is none.
String? switchValue(List<String> args, String name) {
  final prefix = '$name=';
  for (final arg in args) {
    if (arg.startsWith(prefix) && arg.length > prefix.length) {
      return arg.substring(prefix.length);
    }
  }
  return null;
}

/// What the app's own update starts the new download with, so that it opens
/// its window at "Updating qUnleashed…" and runs the setup from there:
/// [toArgs] in the app (`WindowsInstaller.install`), [tryParse] in the window
/// (`lib/main.dart`).
///
/// No argument starts with `/`, which is what tells the download
/// (`windows/packaging/launcher.cs`) to run the app rather than the setup,
/// and [updateSwitch] has it unpack the app into a folder of its own, removed
/// once the window has closed.
class AppUpdateRequest {
  const AppUpdateRequest({
    required this.appPid,
    required this.log,
    required this.ready,
  });

  /// `UpdateSwitch` in launcher.cs, which a test holds.
  static const String updateSwitch = '--update';
  static const String appPidSwitch = '--app-pid';
  static const String logSwitch = '--log';

  /// The app that asked for the update. It closes once the window is up, and
  /// the setup waits for it (`/WAITPID`) before it touches a file.
  final int appPid;

  /// The setup's log, where the app reads it back when the update did not
  /// take.
  final String log;

  /// [readySwitch]'s file, which the window deletes once it is on screen.
  final String ready;

  List<String> toArgs() => [
    updateSwitch,
    '$appPidSwitch=$appPid',
    '$logSwitch=$log',
    '$readySwitch=$ready',
  ];

  /// The request in [args]; null without [updateSwitch], or with a value
  /// missing or a pid that is not a positive number.
  static AppUpdateRequest? tryParse(List<String> args) {
    if (!args.contains(updateSwitch)) return null;
    final appPid = int.tryParse(switchValue(args, appPidSwitch) ?? '');
    final log = switchValue(args, logSwitch);
    final ready = switchValue(args, readySwitch);
    if (appPid == null || appPid <= 0 || log == null || ready == null) {
      return null;
    }
    return AppUpdateRequest(appPid: appPid, log: log, ready: ready);
  }

  /// What the setup is run with: silent, waiting for the app to close, and -
  /// once its own code runs - starting the app again: the new version, or
  /// the copy still installed, which finds the app's note and says the
  /// update did not take. `/WAITPID` and `/RELAUNCH` are the setup script's own,
  /// read in its `[Code]`.
  List<String> get setupSwitches => [
    ...silentSetupSwitches(log),
    '/WAITPID=$appPid',
    '/RELAUNCH=1',
  ];
}
