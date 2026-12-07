import 'dart:io';

/// Keeps [file] from being deleted until the function this returns is
/// called, and returns once that is in place. Calling it again does nothing,
/// so a test can both let go when it is done and register it with
/// `addTearDown` for when it fails first.
///
/// On Windows by holding the file open, which is what keeps a delete from
/// going through there. Elsewhere a file that is open deletes all the same,
/// so its folder is made read-only instead - which does not stop root, and
/// is why this checks that the hold holds before anything relies on it: a
/// test that means to cover a held file and then never meets one passes for
/// the wrong reason.
Future<Future<void> Function()> holdFromDeleting(File file) async {
  final Future<void> Function() release;
  if (Platform.isWindows) {
    final held = await file.open(mode: FileMode.append);
    release = held.close;
  } else {
    final folder = file.parent.path;
    await _chmod('a-w', folder);
    release = () => _chmod('u+w', folder);
  }
  var holding = true;
  Future<void> letGo() async {
    if (!holding) return;
    holding = false;
    await release();
  }

  try {
    file.deleteSync();
  } on FileSystemException {
    return letGo;
  }
  await letGo();
  throw StateError('${file.path} could be deleted while held');
}

Future<void> _chmod(String mode, String path) async {
  final result = await Process.run('chmod', [mode, path]);
  if (result.exitCode != 0) {
    throw ProcessException('chmod', [mode, path], '${result.stderr}');
  }
}
