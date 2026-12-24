import 'package:flipperlib/flipperlib.dart';

/// Whether [client]'s Flipper has a file or a folder at [path]. Blind to case,
/// as the card is.
///
/// Throws when the Flipper does not say. That is not a no: what the callers do
/// next replaces the file that is there.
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
