import 'package:flipperlib/flipperlib.dart' hide File;

import '../../../services/exists_on_flipper.dart';
import '../data/catalog_context.dart';

/// The folder an app goes to when nothing says otherwise. The firmware keeps
/// an app of its own there.
const String kDefaultAppFolder = 'Tools';

/// In the apps folder, and not for apps: what the firmware keeps for itself,
/// and scripts.
const Set<String> _notForApps = {'assets', 'Scripts'};

/// The folders of `/ext/apps` on [client]'s Flipper by name, and the one that
/// holds [fileName] already, or null.
///
/// Asked of the Flipper rather than of the app manager's list, which is empty
/// until that page has been opened. Throws when the Flipper does not answer.
Future<({List<String> folders, String? current})> findAppFolders(
  FlipperClient client,
  String fileName,
) => client.runTask(FlipperRequestPriority.background, () async {
  final found = await _foldersOnCard(client);
  String? current;
  for (final folder in found) {
    if (await existsOnFlipper(client, '$kAppsRoot/$folder/$fileName')) {
      current = folder;
      break;
    }
  }
  final folders = {...found, kDefaultAppFolder}.toList()
    ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  return (folders: folders, current: current);
});

Future<List<String>> _foldersOnCard(FlipperClient client) async {
  try {
    final listing = await client.storageList(
      ListRequest(path: kAppsRoot),
      timeout: const Duration(seconds: 20),
    );
    return [
      for (final part in listing.items)
        for (final entry in part.file)
          if (entry.type == File_FileType.DIR &&
              !entry.name.startsWith('.') &&
              !_notForApps.contains(entry.name))
            entry.name,
    ];
  } on FlipperRpcStorageNotExistException {
    // A new card. The install makes the folder.
    return const [];
  }
}
