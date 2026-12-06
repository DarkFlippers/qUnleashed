import 'dart:io';

/// Keeps [file] from being deleted for [time], and returns once that is in
/// place: `released` completes when the hold is let go.
///
/// On Windows by holding the file open, which is what keeps a delete from
/// going through there. Elsewhere a file that is open deletes all the same,
/// so its folder is made read-only instead - which does not stop root, and
/// is why this checks that the hold holds before anything relies on it: a
/// test that means to cover a held file and then never meets one passes for
/// the wrong reason.
Future<({Future<void> released})> holdFromDeleting(
  File file,
  Duration time,
) async {
  final Future<void> Function() letGo;
  if (Platform.isWindows) {
    final held = await file.open(mode: FileMode.append);
    letGo = held.close;
  } else {
    final folder = file.parent.path;
    await _chmod('a-w', folder);
    letGo = () => _chmod('u+w', folder);
  }
  try {
    file.deleteSync();
  } on FileSystemException {
    return (released: Future<void>.delayed(time, letGo));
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
