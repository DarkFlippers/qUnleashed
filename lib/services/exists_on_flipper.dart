import 'package:flipperlib/flipperlib.dart';

/// Whether [client]'s Flipper has a file or a folder at [path]. Blind to case,
/// as the card is.
///
/// Throws when the Flipper does not say. That is not a no: a caller that takes
/// it for one replaces the file that is there, or tells the user that there is
/// none. The firmware says no by refusing the stat, and this is the one place
/// that has to know (#268).
Future<bool> existsOnFlipper(FlipperClient client, String path) async =>
    await sizeOnFlipper(client, path) != null;

/// The size of the file at [path] on [client]'s Flipper, 0 for a folder, or
/// null when there is neither. Throws as [existsOnFlipper] does.
Future<int?> sizeOnFlipper(FlipperClient client, String path) async {
  try {
    final batch = await client.storageStat(
      StatRequest(path: path),
      // As for a rename: both wait in line behind a file being written, and
      // that wait counts.
      timeout: const Duration(seconds: 30),
    );
    return batch.items.firstOrNull?.file.size ?? 0;
  } on FlipperRpcStorageNotExistException {
    return null;
  }
}

/// Whether the name is taken when [from] is renamed to [to] on [client]'s
/// Flipper, which would delete the file there first (`storage_common_rename`
/// in the firmware). Throws as [existsOnFlipper] does. #725
///
/// The same path in another case is [from] itself, and not taken. Not compared
/// by `devicePathKey`: that would let a rename from `/any/a` to `/ext/a`
/// through, and there the firmware deletes the only copy.
Future<bool> renameIsTaken(
  FlipperClient client,
  String from,
  String to,
) async =>
    to.toLowerCase() != from.toLowerCase() && await existsOnFlipper(client, to);
