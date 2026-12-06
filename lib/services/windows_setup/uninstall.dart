import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../../components/path.dart';
import '../app_update/windows_installer.dart' show StartDetached;
import '../logging.dart';
import '../storage/documents_root.dart'
    show kAppDocumentsFolderName, possibleDocumentsRoots;
import '../storage/paths.dart' show kAppTempNames;

/// What "also delete settings and cache" removes: the app's support folder,
/// and what the app left in the temporary folder ([kAppTempNames]).
///
/// Never the user's own files, wherever they are. Nothing listed is one of
/// [keep] that exists, is inside one, or holds one - compared without case,
/// so on a filesystem that has it this keeps more, never less. [keep] is
/// everywhere those files could be ([possibleDocumentsRoots]): a folder the
/// user chose can be anywhere, the support folder included, and that is also
/// where they go when Documents would not open. That last place is kept
/// whether or not [keep] names it. [support] is listed whole unless it holds
/// a kept folder; then what is in it is listed, less what holds one.
///
/// Only one that exists, because one that does not holds no files: kept
/// anyway, the support folder's own `qUnleashed` - always a place they could
/// go - would leave every uninstall an empty support folder behind.
Future<List<String>> appDataToDelete({
  required Directory support,
  required Directory temp,
  required List<Directory> keep,
}) async {
  final kept = <String>[
    for (final dir in keep)
      if (await dir.exists()) _comparable(dir.path),
  ];
  final inSupport = await support.exists()
      ? await support.list(followLinks: false).toList()
      : const <FileSystemEntity>[];
  for (final e in inSupport) {
    if (_name(e).toLowerCase() == kAppDocumentsFolderName.toLowerCase()) {
      kept.add(_comparable(e.path));
    }
  }

  bool within(String path) {
    final p = _comparable(path);
    return kept.any((k) => p == k || p.startsWith('$k/'));
  }

  bool overlaps(String path) {
    final p = _comparable(path);
    return within(path) || kept.any((k) => k.startsWith('$p/'));
  }

  final out = <String>[];
  if (await support.exists()) {
    if (!overlaps(support.path)) {
      out.add(support.path);
    } else if (!within(support.path)) {
      out.addAll([
        for (final e in inSupport)
          if (!overlaps(e.path)) e.path,
      ]);
    }
  }
  if (await temp.exists()) {
    await for (final e in temp.list(followLinks: false)) {
      if (kAppTempNames.any(_name(e).startsWith) && !overlaps(e.path)) {
        out.add(e.path);
      }
    }
  }
  return out;
}

/// [path] in one spelling: forward slashes, no trailing one, no case.
String _comparable(String path) {
  var p = path.replaceAll(r'\', '/').toLowerCase();
  while (p.length > 1 && p.endsWith('/')) {
    p = p.substring(0, p.length - 1);
  }
  return p;
}

String _name(FileSystemEntity e) =>
    e.uri.pathSegments.lastWhere((s) => s.isNotEmpty, orElse: () => '');

Future<List<String>> _defaultDataToDelete() async => appDataToDelete(
  support: await getApplicationSupportDirectory(),
  temp: await getTemporaryDirectory(),
  keep: await possibleDocumentsRoots(),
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

  /// No uninstaller beside this copy: it was not installed by the setup.
  notInstalled,

  /// The uninstaller would not start: [WindowsUninstallController.error]
  /// says why.
  failed,
}

/// The uninstall window's state, and what its buttons do.
///
/// Inno Setup's uninstaller, started from Windows, starts the installed copy
/// with [uninstallSwitch], waits for [readySwitch]'s file, and ends
/// (`InitializeUninstall` in `windows/packaging/qunleashed.iss`). This asks
/// whether the data goes too, runs that uninstaller again with `/FROMAPP=1`,
/// which it then carries out itself, and ends this process: the uninstaller
/// waits for it (`/WAITPID`), because nothing it holds open can be removed.
///
/// The data is deleted by the uninstaller and not here, for the same reason:
/// this process has the crash reporter's database open in the support folder.
/// What it deletes is what [appDataToDelete] lists, in a file passed as
/// `/DELETEDATA`.
class WindowsUninstallController extends ChangeNotifier {
  WindowsUninstallController({
    required this.uninstaller,
    required this._quit,
    Future<List<String>> Function()? dataToDelete,
    Future<Directory> Function()? workDirectory,
    StartDetached? start,
    int? processId,
  }) : _dataToDelete = dataToDelete ?? _defaultDataToDelete,
       _workDirectory = workDirectory ?? _defaultWorkDirectory,
       _start = start ?? _defaultStart,
       _pid = processId ?? pid,
       _step = uninstaller == null
           ? UninstallStep.notInstalled
           : UninstallStep.confirm;

  /// What the uninstaller starts the app with to open this window.
  /// `UninstallSwitch` in qunleashed.iss is the same, which a test holds.
  static const String uninstallSwitch = '--uninstall';

  /// `--ready=<file>`: the file to create once this window is up. The
  /// uninstaller that started it waits for that file, and uninstalls by
  /// itself when it does not appear: a copy too broken to open this window
  /// can still be removed. `ReadySwitch` in qunleashed.iss, held by a test.
  static const String readySwitch = '--ready';

  /// Inno Setup's uninstaller, beside the executable it installed.
  static const String uninstallerName = 'unins000.exe';

  /// In the temporary folder: the uninstaller's log, and the list of what to
  /// delete. Not in [kAppTempNames], so the list is not on itself.
  static const String workDirectoryName = 'qunleashed-uninstall';
  static const String logName = 'uninstall.log';
  static const String deleteListName = 'delete.txt';

  /// The file [readySwitch] names in [args], or null.
  static String? readyFileIn(List<String> args) {
    const prefix = '$readySwitch=';
    for (final arg in args) {
      if (arg.startsWith(prefix) && arg.length > prefix.length) {
        return arg.substring(prefix.length);
      }
    }
    return null;
  }

  /// Tells the uninstaller waiting on [readyFile] that this window is up, so
  /// it ends rather than uninstalling by itself.
  static Future<void> sayWindowIsOpen(String readyFile) =>
      File(readyFile).writeAsString('');

  /// The uninstaller beside [executablePath], when there is one.
  static Future<String?> uninstallerBeside(String executablePath) async {
    final file = File(
      pathJoin([File(executablePath).parent.path, uninstallerName]),
    );
    return await file.exists() ? file.path : null;
  }

  /// From the temporary folder rather than this process's own, which is the
  /// install folder: a process started there would hold it until it ended.
  static Future<void> _defaultStart(String executable, List<String> args) =>
      Process.start(
        executable,
        args,
        mode: ProcessStartMode.detached,
        workingDirectory: Directory.systemTemp.path,
      );

  /// The uninstaller to start; null when this copy has none.
  final String? uninstaller;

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

  /// Whether the uninstall is being prepared: the window takes no other
  /// answer meanwhile.
  bool get busy => _busy;

  /// Whether the app's settings and cache go too. Off unless asked for.
  bool get deleteData => _deleteData;
  set deleteData(bool value) {
    if (value == _deleteData || _busy) return;
    _deleteData = value;
    notifyListeners();
  }

  /// Starts the uninstaller and ends this process, or says why it could not.
  ///
  /// `/SILENT` rather than `/VERYSILENT`: this window is gone by the time the
  /// uninstaller works, and its progress window is what says it is working.
  /// `/SILENT` is also what keeps it from asking "are you sure" again.
  Future<void> uninstall() async {
    final uninstaller = this.uninstaller;
    if (uninstaller == null || _busy || _leaving) return;
    _busy = true;
    notifyListeners();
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
      // Cancel may have been pressed while the list was being made.
      if (_leaving) return;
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
