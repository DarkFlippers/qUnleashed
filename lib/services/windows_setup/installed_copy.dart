import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:win32_registry/win32_registry.dart';

import '../../components/path.dart';
import '../app_update/app_version.dart';
import '../app_update/windows_installer.dart';

/// An installed copy [InstalledCopy.start] would not start: a file it needs
/// is missing. Its text is [InstalledCopy.whyNotWhole]'s.
class InstalledCopyNotWhole implements Exception {
  const InstalledCopyNotWhole(this.why);

  final String why;

  @override
  String toString() => why;
}

/// The copy of qUnleashed the Windows setup installed, as the uninstall entry
/// it writes describes it.
class InstalledCopy {
  /// For tests: a copy is what [read] finds, which checks that the folder
  /// holds the executable.
  @visibleForTesting
  const InstalledCopy({required this.directory, required this.version});

  /// Where the setup puts the uninstall entry: `{AppId}_is1`, with `AppId`
  /// from `windows/packaging/qunleashed.iss`. That id never changes - a new
  /// one would be a second, unrelated app - and a test holds the two equal.
  static const String uninstallKey =
      r'Software\Microsoft\Windows\CurrentVersion\Uninstall'
      r'\{99F01904-4626-4F6C-8C8B-59D47FD05AF7}_is1';

  static const String executableName = 'qunleashed.exe';

  /// The folder it is in: `%LOCALAPPDATA%\Programs\qUnleashed`, unless the
  /// install chose another - the setup wizard's folder page, or `/DIR=` from
  /// winget or a script.
  final String directory;

  /// The version the entry names, or null when it names none this build can
  /// read.
  final AppVersion? version;

  String get executable => pathJoin([directory, executableName]);

  /// The AOT snapshot, under [directory]: without it the executable starts
  /// and exits again with no window and no word, which the download handing
  /// over to it could not tell from success. `AotSnapshot` in
  /// qunleashed.iss, which checks for it too; a test holds the two equal.
  static const List<String> snapshotPath = ['data', 'app.so'];

  /// Why this copy will not start, when that shows without starting it: its
  /// snapshot is missing. Null when it looks whole.
  Future<String?> whyNotWhole() async {
    final snapshot = pathJoin([directory, ...snapshotPath]);
    return await File(snapshot).exists() ? null : '$snapshot is missing';
  }

  /// Starts this copy, so that it outlives this process.
  ///
  /// Checked first, and every time: a copy without its snapshot starts, and
  /// exits again with no window after the one that started it has gone - and
  /// whatever took the snapshot away once can take it again after a setup.
  /// Throws [InstalledCopyNotWhole] then, and what [start] throws otherwise.
  Future<void> start(StartDetached start) async {
    final missing = await whyNotWhole();
    if (missing != null) throw InstalledCopyNotWhole(missing);
    await start(executable, const []);
  }

  /// Reads the current user's entry. Null when there is none, or when the
  /// folder it names has no executable - an entry an uninstall left behind,
  /// or a folder deleted by hand - which is no copy to open or update over.
  ///
  /// Throws when the registry cannot be read at all.
  static Future<InstalledCopy?> read() async {
    final location = CURRENT_USER.getString(
      'InstallLocation',
      path: uninstallKey,
    );
    if (location == null || location.trim().isEmpty) return null;
    // Inno Setup writes the folder with a trailing backslash.
    final directory = location.trim().replaceFirst(RegExp(r'[\\/]+$'), '');
    final copy = InstalledCopy(
      directory: directory,
      version: AppVersion.tryParse(
        CURRENT_USER.getString('DisplayVersion', path: uninstallKey) ?? '',
      ),
    );
    return await File(copy.executable).exists() ? copy : null;
  }
}
