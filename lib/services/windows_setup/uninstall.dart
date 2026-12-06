import 'dart:io';
import 'dart:math' show max;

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
/// Never the user's own files. The app keeps them in a folder named
/// [kAppDocumentsFolderName] wherever they go - Documents, a folder the user
/// chose, the support folder when Documents would not open - so every folder
/// by that name inside what would go is kept, and a link by that name without
/// following it: the one in use, and as well one chosen before and since
/// replaced, or one whose choice cannot be read now.
/// [keep] adds those the app would use today ([possibleDocumentsRoots]), for
/// where a name cannot tell: the files folder is [support] itself, or holds
/// it. Only the ones that exist, since one that does not holds no files.
///
/// Nothing listed is a kept folder, is inside one or holds one - compared
/// without case, so on a filesystem that has it this keeps more, never less.
/// What holds one is not listed, and what is in it is, the same way down.
Future<List<String>> appDataToDelete({
  required Directory support,
  required Directory temp,
  required List<Directory> keep,
}) async {
  final roots = <FileSystemEntity>[if (await support.exists()) support];
  if (await temp.exists()) {
    await for (final e in temp.list(followLinks: false)) {
      if (kAppTempNames.any(_name(e).startsWith)) roots.add(e);
    }
  }
  final kept = <String>[
    for (final dir in keep)
      if (await dir.exists()) _comparable(dir.path),
  ];
  // Inside each, never the root itself: on Windows the support folder has
  // the same name. A link by that name counts too - a files folder moved to
  // another drive and left behind as a junction - and nothing follows it.
  for (final root in roots.whereType<Directory>()) {
    await for (final e in root.list(recursive: true, followLinks: false)) {
      if (e is! File &&
          _name(e).toLowerCase() == kAppDocumentsFolderName.toLowerCase()) {
        kept.add(_comparable(e.path));
      }
    }
  }

  final out = <String>[];
  Future<void> collect(FileSystemEntity e) async {
    final p = _comparable(e.path);
    if (kept.any((k) => p == k || p.startsWith('$k/'))) return;
    if (!kept.any((k) => k.startsWith('$p/'))) {
      out.add(e.path);
    } else if (e is Directory) {
      await for (final inside in e.list(followLinks: false)) {
        await collect(inside);
      }
    }
  }

  for (final root in roots) {
    await collect(root);
  }
  return out;
}

/// [path] in one spelling: forward slashes, one at a time and none at the
/// end, no case. A folder picked as `D:\x\` reaches here as `D:\x\\qUnleashed`.
String _comparable(String path) {
  var p = path.replaceAll(RegExp(r'[\\/]+'), '/').toLowerCase();
  if (p.length > 1 && p.endsWith('/')) p = p.substring(0, p.length - 1);
  return p;
}

/// The last part of [e]'s path, which a listing never ends in a separator.
/// Cut, not parsed: on a %TEMP% of fifteen thousand entries a `Uri` for each
/// was most of the scan.
String _name(FileSystemEntity e) {
  final path = e.path;
  return path.substring(max(path.lastIndexOf(r'\'), path.lastIndexOf('/')) + 1);
}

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

  /// Opened without an uninstaller to run: by hand, not by Windows.
  notInstalled,

  /// The uninstall did not start - the list of what to delete could not be
  /// made, or the uninstaller would not run: [WindowsUninstallController.error]
  /// says why. Nothing was removed.
  failed,
}

/// The uninstall window's state, and what its buttons do.
///
/// Inno Setup's uninstaller, started from Windows, starts the installed copy
/// with [uninstallSwitch], [readySwitch] and [uninstallerSwitch], waits for
/// the window to delete [readySwitch]'s file, and ends (`InitializeUninstall`
/// in `windows/packaging/qunleashed.iss`). This asks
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

  /// `--ready=<file>`: the file to delete once this window is up. The
  /// uninstaller that started it made it, waits for it to go, and when it
  /// does not, deletes it itself and uninstalls by itself: a copy too broken
  /// to open this window can still be removed. `ReadySwitch` in
  /// qunleashed.iss, held by a test.
  static const String readySwitch = '--ready';

  /// `--uninstaller=<path>`: the uninstaller that started this, to run again.
  /// Named by itself rather than looked for: in a folder another Inno setup
  /// used first, it is `unins001.exe` or later, and `unins000.exe` there is
  /// the other program's. `UninstallerSwitch` in qunleashed.iss, held by a
  /// test.
  static const String uninstallerSwitch = '--uninstaller';

  /// In the temporary folder: the uninstaller's log, and the list of what to
  /// delete. Not in [kAppTempNames], so the list is not on itself.
  static const String workDirectoryName = 'qunleashed-uninstall';
  static const String logName = 'uninstall.log';
  static const String deleteListName = 'delete.txt';

  /// The file [readySwitch] names in [args], or null.
  static String? readyFileIn(List<String> args) => _valueIn(args, readySwitch);

  /// The uninstaller [uninstallerSwitch] names in [args], or null.
  static String? uninstallerIn(List<String> args) =>
      _valueIn(args, uninstallerSwitch);

  static String? _valueIn(List<String> args, String name) {
    final prefix = '$name=';
    for (final arg in args) {
      if (arg.startsWith(prefix) && arg.length > prefix.length) {
        return arg.substring(prefix.length);
      }
    }
    return null;
  }

  /// Tells the uninstaller waiting on [readyFile] that this window is up, by
  /// deleting it, so the uninstaller ends rather than uninstalling by itself.
  ///
  /// When it cannot - normally because the uninstaller stopped waiting and
  /// deleted it first; any other failure leaves the file for the uninstaller
  /// to find when its wait ends - it uninstalls by itself, so this window
  /// must not stay beside it, and closes.
  Future<void> windowIsOpen(String readyFile) async {
    try {
      await File(readyFile).delete();
    } on FileSystemException catch (e) {
      // Caught: the uninstall goes on without this window, as designed.
      // Usually this copy was too slow to open it, which is worth knowing of.
      LogService.caught(
        '[Uninstall] could not tell the uninstaller this window is open, so '
        'it closes and the uninstaller goes on alone: $e',
      );
      await cancel();
    }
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

  /// Why the uninstall did not start - the list of what to delete could not
  /// be made, or the uninstaller would not run - after it did not.
  String? get error => _error;

  /// Whether the uninstall is being prepared: Uninstall and the box wait for
  /// it. Cancel still works, and wins.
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
    final List<String> args;
    try {
      args = await _arguments();
    } catch (e, st) {
      return _fail('the list of what to delete could not be made', e, st);
    }
    // Cancel may have been pressed while the list was being made.
    if (_leaving) return;
    try {
      await _start(uninstaller, args);
    } catch (e, st) {
      return _fail('the uninstaller did not start', e, st);
    }
    _leaving = true;
    await _quit();
  }

  Future<List<String>> _arguments() async {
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
      await list.writeAsString('\uFEFF${(await _dataToDelete()).join('\r\n')}');
      args.add('/DELETEDATA=${list.path}');
    }
    return args;
  }

  void _fail(String what, Object e, StackTrace st) {
    // Warn: the user asked to uninstall and nothing happened.
    LogService.warn('[Uninstall] $what: ${LogService.describe(e, st)}');
    _error = '$e';
    _step = UninstallStep.failed;
    _busy = false;
    notifyListeners();
  }

  /// Closes the window, and with it this process, uninstalling nothing.
  Future<void> cancel() async {
    if (_leaving) return;
    _leaving = true;
    await _quit();
  }
}
