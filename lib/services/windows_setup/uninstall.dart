import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../../components/path.dart';
import '../app_update/windows_installer.dart' show StartDetached;
import '../logging.dart';
import '../storage/documents_root.dart' show kAppDocumentsFolderName;
import '../storage/paths.dart' show kAppTempNames;
import 'installed_copy.dart';

/// What "also delete settings and cache" removes: the app's support folder,
/// and what the app left in the temporary folder ([kAppTempNames]).
///
/// Never the user's own files. Those are in a `qUnleashed` folder - in
/// Documents, in a folder they chose, or, when Documents would not open,
/// inside [support] itself. That last one is why [support] is listed by what
/// is in it, less that folder, whenever it holds one.
Future<List<String>> appDataToDelete({
  required Directory support,
  required Directory temp,
}) async {
  final out = <String>[];
  if (await support.exists()) {
    final entries = await support.list(followLinks: false).toList();
    bool userFiles(FileSystemEntity e) =>
        _name(e).toLowerCase() == kAppDocumentsFolderName.toLowerCase();
    if (entries.any(userFiles)) {
      out.addAll(entries.where((e) => !userFiles(e)).map((e) => e.path));
    } else {
      out.add(support.path);
    }
  }
  if (await temp.exists()) {
    await for (final e in temp.list(followLinks: false)) {
      final name = _name(e);
      if (kAppTempNames.any(name.startsWith)) out.add(e.path);
    }
  }
  return out;
}

String _name(FileSystemEntity e) =>
    e.uri.pathSegments.lastWhere((s) => s.isNotEmpty, orElse: () => '');

Future<List<String>> _defaultDataToDelete() async => appDataToDelete(
  support: await getApplicationSupportDirectory(),
  temp: await getTemporaryDirectory(),
);

Future<Directory> _defaultWorkDirectory() async => Directory(
  pathJoin([
    (await getTemporaryDirectory()).path,
    WindowsUninstallController.workDirectoryName,
  ]),
);

/// Where the uninstall window is.
enum UninstallStep {
  /// Uninstall, with or without the data, or Cancel.
  confirm,

  /// No installed copy, or none that names its uninstaller.
  notInstalled,

  /// The uninstaller would not start: [WindowsUninstallController.error]
  /// says why.
  failed,
}

/// The uninstall window's state, and what its buttons do.
///
/// Inno Setup's uninstaller, started from Windows, starts the installed copy
/// with [uninstallSwitch] and ends (`InitializeUninstall` in
/// `windows/packaging/qunleashed.iss`). This asks whether the data goes too,
/// runs that uninstaller again with `/FROMAPP=1`, which it then carries out
/// itself, and ends this process: the uninstaller waits for it (`/WAITPID`),
/// because nothing it holds open can be removed.
///
/// The data is deleted by the uninstaller and not here, for the same reason:
/// this process has the crash reporter's database open in the support folder.
/// What it deletes is what [appDataToDelete] lists, in a file passed as
/// `/DELETEDATA`.
class WindowsUninstallController extends ChangeNotifier {
  WindowsUninstallController({
    required this.installed,
    required this._quit,
    Future<List<String>> Function()? dataToDelete,
    Future<Directory> Function()? workDirectory,
    StartDetached? start,
    int? processId,
  }) : _dataToDelete = dataToDelete ?? _defaultDataToDelete,
       _workDirectory = workDirectory ?? _defaultWorkDirectory,
       _start = start ?? _defaultStart,
       _pid = processId ?? pid,
       _step = installed?.uninstaller == null
           ? UninstallStep.notInstalled
           : UninstallStep.confirm;

  /// What the uninstaller starts the app with to open this window.
  /// `UninstallSwitch` in qunleashed.iss is the same, which a test holds.
  static const String uninstallSwitch = '--uninstall';

  /// In the temporary folder: the uninstaller's log, and the list of what to
  /// delete. Not in [kAppTempNames], so the list is not on itself.
  static const String workDirectoryName = 'qunleashed-uninstall';
  static const String logName = 'uninstall.log';
  static const String deleteListName = 'delete.txt';

  static Future<void> _defaultStart(String executable, List<String> args) =>
      Process.start(executable, args, mode: ProcessStartMode.detached);

  /// The copy being uninstalled; null when none is installed.
  final InstalledCopy? installed;

  final Future<void> Function() _quit;
  final Future<List<String>> Function() _dataToDelete;
  final Future<Directory> Function() _workDirectory;
  final StartDetached _start;
  final int _pid;

  UninstallStep _step;
  bool _deleteData = false;
  String? _error;
  bool _busy = false;
  bool _leaving = false;

  UninstallStep get step => _step;

  /// Why the uninstaller would not start, after it would not.
  String? get error => _error;

  /// Whether the app's settings and cache go too. Off unless asked for.
  bool get deleteData => _deleteData;
  set deleteData(bool value) {
    if (value == _deleteData) return;
    _deleteData = value;
    notifyListeners();
  }

  /// Starts the uninstaller and ends this process, or says why it could not.
  ///
  /// `/SILENT` rather than `/VERYSILENT`: this window is gone by the time the
  /// uninstaller works, and its progress window is what says it is working.
  Future<void> uninstall() async {
    final uninstaller = installed?.uninstaller;
    if (uninstaller == null || _busy || _leaving) return;
    _busy = true;
    try {
      final work = await _workDirectory();
      await work.create(recursive: true);
      final args = [
        '/FROMAPP=1',
        '/SILENT',
        '/SUPPRESSMSGBOXES',
        '/NORESTART',
        '/WAITPID=$_pid',
        '/LOG=${pathJoin([work.path, logName])}',
      ];
      if (_deleteData) {
        final list = File(pathJoin([work.path, deleteListName]));
        // UTF-8 with a byte order mark: Inno Setup reads it either way, and
        // with one nothing has to guess. A profile folder named in Cyrillic
        // is the common case, not the edge.
        await list.writeAsString('﻿${(await _dataToDelete()).join('\r\n')}');
        args.add('/DELETEDATA=${list.path}');
      }
      await _start(uninstaller, args);
    } catch (e, st) {
      final why = LogService.describe(e, st);
      // Warn: the user asked to uninstall and nothing happened.
      LogService.warn('[Uninstall] the uninstaller did not start: $why');
      _error = '$e';
      _step = UninstallStep.failed;
      _busy = false;
      notifyListeners();
      return;
    }
    _leaving = true;
    await _quit();
  }

  /// Closes the window, and with it this process, uninstalling nothing.
  Future<void> cancel() async {
    if (_leaving) return;
    _leaving = true;
    await _quit();
  }
}
