import 'dart:io' as io;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:qunleashed/services/logging.dart';

/// Writes [bytes] over what is in [file], or into a new one. When it fails, the
/// file holds what it held.
///
/// `writeAsBytes` empties the file first, so a disk that is full, or another
/// program that has the file locked, leaves neither the old contents nor the
/// new. Here what makes the file longer goes first, because that is the part a
/// full disk refuses, and after any failure the old contents are put back. The
/// log says so when the system refuses that too.
///
/// Not a second file that is renamed onto the first: the folder can be the
/// user's, and the file can be a link or have permissions of its own.
void overwriteSync(io.File file, Uint8List bytes) {
  // `append` opens the file for writing without emptying it.
  final out = file.openSync(mode: io.FileMode.append);
  try {
    final held = out.lengthSync();
    final over = math.min(held, bytes.length);
    out.setPositionSync(0);
    final old = out.readSync(held);
    try {
      if (bytes.length > held) {
        out
          ..setPositionSync(held)
          ..writeFromSync(bytes, held)
          ..flushSync();
      }
      // Shorter comes last: Windows refuses that while another program has the
      // file mapped into its memory.
      out
        ..setPositionSync(0)
        ..writeFromSync(bytes, 0, over)
        ..truncateSync(bytes.length)
        ..flushSync();
    } catch (_) {
      _putBack(out, old, over);
      rethrow;
    }
  } finally {
    out.closeSync();
  }
}

/// Makes [out] hold [old] again, after a save that wrote over no more than its
/// first [over] bytes.
void _putBack(io.RandomAccessFile out, Uint8List old, int over) {
  // Two steps, so that one that is refused does not stop the other.
  _attempt(() {
    if (out.lengthSync() > old.length) out.truncateSync(old.length);
  });
  _attempt(() {
    // Only what can have changed: another program may have the rest locked.
    final changed = out.lengthSync() < old.length ? old.length : over;
    out
      ..setPositionSync(0)
      ..writeFromSync(old, 0, changed)
      ..flushSync();
  });
}

/// The caller gets the failure of the save, so this one is only logged. By
/// type, because the message has the path in it.
void _attempt(void Function() step) {
  try {
    step();
  } on io.FileSystemException catch (e) {
    LogService.caught(
      '[Storage] putting back what a file held was refused: ${e.runtimeType}',
    );
  }
}
