import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:win32_registry/win32_registry.dart';

import '../../components/path.dart';
import '../app_update/app_version.dart';

/// The copy of qUnleashed the Windows setup installed, as the uninstall entry
/// it writes describes it.
class InstalledCopy {
  const InstalledCopy({
    required this.directory,
    required this.version,
    this.uninstaller,
  });

  /// Where the setup puts the uninstall entry: `{AppId}_is1`, with `AppId`
  /// from `windows/packaging/qunleashed.iss`. That id never changes - a new
  /// one would be a second, unrelated app - and a test holds the two equal.
  static const String uninstallKey =
      r'Software\Microsoft\Windows\CurrentVersion\Uninstall'
      r'\{99F01904-4626-4F6C-8C8B-59D47FD05AF7}_is1';

  static const String executableName = 'qunleashed.exe';

  /// The folder it is in: `%LOCALAPPDATA%\Programs\qUnleashed`, unless an
  /// interactive install of an earlier setup chose another.
  final String directory;

  /// The version the entry names, or null when it names none this build can
  /// read.
  final AppVersion? version;

  /// The uninstaller the entry names - Inno Setup's `unins000.exe` in
  /// [directory] - or null when it names none.
  final String? uninstaller;

  String get executable => pathJoin([directory, executableName]);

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
      uninstaller: uninstallerOf(
        CURRENT_USER.getString('UninstallString', path: uninstallKey),
      ),
    );
    return await File(copy.executable).exists() ? copy : null;
  }

  /// The executable an entry's `UninstallString` runs. Inno Setup writes it
  /// quoted, and switches may follow the quotes; unquoted, a path with a
  /// space in it cannot be told from one with switches, so it is taken whole.
  @visibleForTesting
  static String? uninstallerOf(String? command) {
    final trimmed = command?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    if (!trimmed.startsWith('"')) return trimmed;
    final end = trimmed.indexOf('"', 1);
    final path = end < 0 ? trimmed.substring(1) : trimmed.substring(1, end);
    return path.isEmpty ? null : path;
  }
}
