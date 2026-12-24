import 'package:flipperlib/flipperlib.dart';

/// Whether [client]'s Flipper has a file or a folder at [path]. Blind to case,
/// as the card is.
///
/// Throws when the Flipper does not say. That is not a no: what the callers do
/// next replaces the file that is there. #268 retires this.
Future<bool> existsOnFlipper(FlipperClient client, String path) async {
  try {
    await client.storageStat(
      StatRequest(path: path),
      // As long as a rename: either waits for a file being written.
      timeout: const Duration(seconds: 30),
    );
    return true;
  } on FlipperRpcStorageNotExistException {
    return false;
  }
}

/// Whether the name is taken when [from] is renamed to [to] on [client]'s
/// Flipper, which would delete the file there first (`storage_common_rename`
/// in the firmware). Throws as [existsOnFlipper] does. #725
///
/// The same path in another case is [from] itself, and not taken. By
/// `devicePathKey` it would be [from] itself in too many places: from `/any`
/// to `/ext` the firmware deletes the only copy.
Future<bool> renameIsTaken(
  FlipperClient client,
  String from,
  String to,
) async =>
    to.toLowerCase() != from.toLowerCase() && await existsOnFlipper(client, to);
