import 'dart:io' as io;

import 'package:path_provider/path_provider.dart';

import '../logging.dart';
import '../../components/path.dart';
import 'documents_root.dart';

/// Where the root is lives next door, and every caller gets it from here.
///
/// Re-exported rather than moved-and-updated across the thirty call sites that
/// import this file. The split is one-way on purpose: `documents_root.dart`
/// answers "which folder, and is it the one we wanted", this file answers
/// "which folder inside it". Before #514 both lived here and the first
/// question had no second answer.
///
/// Narrowed to the five names that are actually reached through this file -
/// audited across `lib/` and `test/`. Everything else in that library is used
/// only by files that import it directly, so a wholesale export would leave
/// the doc above as the only thing stopping the next one from reaching
/// `resolveDocumentsRoot` through here. This way the compiler holds the
/// boundary the paragraph asserts.
export 'documents_root.dart'
    show
        appDocumentsDirectory,
        debugUseDocumentsRoot,
        debugWindowsDocumentsDirectory,
        desktopHomeDirectory,
        userDocumentsDirectory;

const String kDevicesFolderName = 'Devices';
const String kAppsCatalogFileName = '.catalog.json';
const String kScreenshotsFolderName = 'Screenshots';
const String kRecordingsFolderName = 'Recordings';
const String kAnimationsFolderName = 'Animations';
const String kProjectsFolderName = 'Projects';
const String kResourcesFolderName = '.resources';
const String kIrLibFolderName = 'irlib';
const String kAtpFolderName = 'all-the-plugins';
const String kAtpIndexFileName = 'index.txt';

/// Name of the last connected device, written by the archive to
/// `Devices/.last_device`. Lets offline screens resolve their local folder.
Future<String?> lastDeviceName() async {
  try {
    final root = await appDevicesDirectory();
    final file = io.File(pathJoin([root.path, '.last_device']));
    if (!await file.exists()) return null;
    final raw = (await file.readAsString()).trim();
    return raw.isEmpty ? null : raw;
  } catch (_) {
    return null;
  }
}

Future<io.File> installedCatalogFile(String deviceName) async {
  final root = await appDevicesDirectory();
  return io.File(
    pathJoin([
      root.path,
      sanitizePathSegment(deviceName),
      'apps',
      kAppsCatalogFileName,
    ]),
  );
}

/// Local mirror of the device's `/ext/apps`, where the manager backs up every
/// `.fap`. Lives at `Devices/<name>/apps`.
Future<io.Directory> appsBackupDirectory(String deviceName) async {
  final root = await appDevicesDirectory();
  final dir = io.Directory(
    pathJoin([root.path, sanitizePathSegment(deviceName), 'apps']),
  );
  await dir.create(recursive: true);
  return dir;
}

String? normalizeFlipperDeviceName(String? raw) {
  if (raw == null) return null;
  var name = raw.trim();
  final prefix = RegExp(r'^flipper[\s_-]+', caseSensitive: false);
  name = name.replaceFirst(prefix, '').trim();
  return name.isEmpty ? null : name;
}

Future<io.Directory> appDevicesDirectory() async {
  final root = await appDocumentsDirectory();
  final dir = io.Directory(pathJoin([root.path, kDevicesFolderName]));
  await dir.create(recursive: true);
  return dir;
}

Future<io.Directory> appResourcesDirectory() async {
  final root = await appDocumentsDirectory();
  final dir = io.Directory(pathJoin([root.path, kResourcesFolderName]));
  await dir.create(recursive: true);
  return dir;
}

Future<io.Directory> irLibRepositoryDirectory() async {
  final root = await appResourcesDirectory();
  return io.Directory(pathJoin([root.path, kIrLibFolderName]));
}

Future<io.Directory> atpRepositoryDirectory() async {
  final root = await appResourcesDirectory();
  final dir = io.Directory(pathJoin([root.path, kAtpFolderName]));
  await dir.create(recursive: true);
  return dir;
}

Future<io.File> atpIndexFile() async {
  final root = await atpRepositoryDirectory();
  return io.File(pathJoin([root.path, kAtpIndexFileName]));
}

// What the app leaves in the system's temporary folder, by name or by the
// start of one. Windows' "delete settings and cache" on uninstall removes
// whatever there starts with an entry of [kAppTempNames], so a new scratch
// folder there takes its name from a constant in that list - and every one
// starts with `qunleashed`, because the temporary folder is shared with every
// other program and a generic prefix would delete theirs too.
const String kAppUpdateTempName = 'qunleashed-update';
const String kShareTempName = 'qunleashed_share';
const String kDroppedTempName = 'qunleashed_dropped';
const String kDraggedTempName = 'qunleashed_dragged';
const String kCopiedTempName = 'qunleashed_copied';
const String kFirmwareTempPrefix = 'qunleashed-fw-';
const String kManifestTempPrefix = 'qunleashed-manifest-';
const String kIrDownloadTempPrefix = 'qunleashed-irdb-';

/// What the one Windows download writes when it cannot start the app, or when
/// the app ends with an error and a file of it is missing: `LaunchErrorFile` in
/// `windows/packaging/launcher.cs`.
const String kLaunchErrorTempName = 'qunleashed-launch-error.txt';

/// Where the one Windows download unpacks the app to run it, and - in a
/// folder per run, removed after - its setup to hand switches to or the app
/// for an update's window: `windows/packaging/launcher.cs`, which a test
/// holds to these.
const String kDownloadAppTempPrefix = 'qunleashed-self-';
const String kDownloadSetupTempPrefix = 'qunleashed-setup-';

/// Everything above, for the uninstall to match against.
const List<String> kAppTempNames = [
  kAppUpdateTempName,
  kShareTempName,
  kDroppedTempName,
  kDraggedTempName,
  kCopiedTempName,
  kFirmwareTempPrefix,
  kManifestTempPrefix,
  kIrDownloadTempPrefix,
  kDownloadAppTempPrefix,
  kDownloadSetupTempPrefix,
  kLaunchErrorTempName,
];

/// Where the Windows app update downloads its setup, and where that setup
/// writes its log. Not created here: only an update needs it.
Future<io.Directory> appUpdateDirectory() async {
  final base = await getTemporaryDirectory();
  return io.Directory(pathJoin([base.path, kAppUpdateTempName]));
}

Future<io.Directory> shareCacheDirectory() async {
  final base = await getTemporaryDirectory();
  final dir = io.Directory(pathJoin([base.path, kShareTempName]));
  await dir.create(recursive: true);
  return dir;
}

/// A fresh folder for files another application dropped onto this one, one
/// per drop so two drops cannot overwrite each other's files.
Future<io.Directory> droppedFilesDirectory() =>
    _transferScratch(kDroppedTempName);

/// A fresh folder for a file dragged out of the app to be copied into before
/// another application is handed its path.
Future<io.Directory> draggedFilesDirectory() =>
    _transferScratch(kDraggedTempName);

/// Where a text too big for the clipboard's own write carries as a file, one
/// uniquely named `.txt` per copy, for `copyTextToClipboard` in
/// `components/clipboard.dart`.
///
/// Under the temporary folder rather than Documents, because the file has to
/// outlive the app - the clipboard buffer does - but is scratch, not a
/// document: the OS reclaims what it keeps, and Windows' "delete settings and
/// cache" takes the whole folder with [kAppTempNames]. Nothing prunes it
/// while the app runs, the same as the dropped and dragged folders beside it;
/// every copy adds a file and none is ever removed until then.
Future<io.Directory> copiedFilesDirectory() async {
  final base = await getTemporaryDirectory();
  final dir = io.Directory(pathJoin([base.path, kCopiedTempName]));
  await dir.create(recursive: true);
  return dir;
}

Future<io.Directory> _transferScratch(String name) async {
  final base = await getTemporaryDirectory();
  final dir = io.Directory(
    pathJoin([base.path, name, '${DateTime.now().microsecondsSinceEpoch}']),
  );
  await dir.create(recursive: true);
  return dir;
}

Future<io.Directory> appScreenshotsDirectory() async {
  final root = await appDocumentsDirectory();
  final dir = io.Directory(pathJoin([root.path, kScreenshotsFolderName]));
  await dir.create(recursive: true);
  return dir;
}

Future<io.Directory> appRecordingsDirectory() async {
  final root = await appDocumentsDirectory();
  final dir = io.Directory(pathJoin([root.path, kRecordingsFolderName]));
  await dir.create(recursive: true);
  return dir;
}

Future<io.Directory> appAnimationsDirectory() async {
  final root = await appDocumentsDirectory();
  final dir = io.Directory(pathJoin([root.path, kAnimationsFolderName]));
  await dir.create(recursive: true);
  return dir;
}

/// Saved Pixel Draw projects (each a Dolphin animation folder: meta.txt +
/// frame_*.bm). Lives under `Animations/Projects`.
Future<io.Directory> appProjectsDirectory() async {
  final root = await appAnimationsDirectory();
  final dir = io.Directory(pathJoin([root.path, kProjectsFolderName]));
  await dir.create(recursive: true);
  return dir;
}

const String kDolphinAnimationsFolderName = 'Dolphin';

/// Local mirror of the Flipper's `/ext/dolphin` directory, where each
/// sub-folder is one animation (meta.txt + frame_*.bm) and a manifest.txt
/// describes the set. Lives under `Animations/Dolphin`.
Future<io.Directory> appDolphinAnimationsDirectory() async {
  final root = await appAnimationsDirectory();
  final dir = io.Directory(pathJoin([root.path, kDolphinAnimationsFolderName]));
  await dir.create(recursive: true);
  return dir;
}

Future<io.Directory> legacyApplicationDocumentsDirectory(
  Iterable<String> parts,
) async {
  final base = await getApplicationDocumentsDirectory();
  return io.Directory(pathJoin([base.path, ...parts]));
}

/// Adds up the files under [dir], skipping what it cannot measure.
///
/// The figure reaches the user as a size on the storage screen, so a partial
/// one is a wrong number presented as a fact. Both ways it can go short say
/// so: files that would not answer their length, and a walk that stopped.
///
/// Counted and reported once rather than per file - a folder the OS has
/// locked fails every entry in it, and a line each is a log nobody reads.
Future<int> directorySize(io.Directory dir) async {
  if (!await dir.exists()) return 0;
  var total = 0;
  var skipped = 0;
  try {
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is! io.File) continue;
      try {
        total += await entity.length();
      } catch (_) {
        skipped++;
      }
    }
  } catch (e) {
    LogService.warn('[Storage] stopped measuring "${dir.path}" early: $e');
  }
  if (skipped > 0) {
    LogService.warn(
      '[Storage] could not measure $skipped file(s) under "${dir.path}"',
    );
  }
  return total;
}

/// Empties [dir], leaving behind what will not delete.
///
/// A file held open by another process, or one the OS refuses, used to leave
/// the screen reporting a cleared cache over a folder that still has things
/// in it. Reported once with a count, for the same reason as the walk above.
Future<void> clearDirectory(io.Directory dir) async {
  if (!await dir.exists()) return;
  var left = 0;
  await for (final entity in dir.list(followLinks: false)) {
    try {
      await entity.delete(recursive: true);
    } catch (_) {
      left++;
    }
  }
  if (left > 0) {
    LogService.warn(
      '[Storage] could not remove $left entr(ies) from "${dir.path}"',
    );
  }
}

const String kIrLibSettingsFileName = '.irlib.settings.json';

Future<io.File> irLibSettingsFile() async {
  final root = await appResourcesDirectory();
  return io.File(pathJoin([root.path, kIrLibSettingsFileName]));
}
