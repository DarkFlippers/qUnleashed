// The plumbing every native feature in this app needs: loading a bundled
// library, looking a symbol up in it, spawning the isolate the call blocks in,
// and - from `native_progress.dart` - the shared memory a running engine reports
// through.
//
// Outside any feature folder on purpose. It lived in `pages/tools/mifare/` for
// as long as MIFARE key recovery was the only caller, and then SubGHz seed
// recovery imported it from a sibling tool's folder, which is how its own prose
// came to describe half of its callers. Whatever is added here addresses *a*
// native engine, not one of them.
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'logging.dart';

export 'native_progress.dart';

/// Opens a bundled qUnleashed native FFI library by its base name (without the
/// `lib` prefix / platform extension).
///
/// Raises [NativeEngineUnavailable] when the library is missing or the platform
/// has no build of it, so that a packaging fault can be told apart from an
/// engine that ran and failed.
DynamicLibrary openNativeLibrary(String base) {
  try {
    if (Platform.isAndroid || Platform.isLinux) {
      return DynamicLibrary.open('lib$base.so');
    }
    if (Platform.isWindows) {
      final executableDir = File(Platform.resolvedExecutable).parent.path;
      final bundledPath = '$executableDir${Platform.pathSeparator}$base.dll';
      if (File(bundledPath).existsSync()) {
        return DynamicLibrary.open(bundledPath);
      }
      return DynamicLibrary.open('$base.dll');
    }
    if (Platform.isMacOS || Platform.isIOS) {
      return DynamicLibrary.process();
    }
  } catch (e) {
    throw NativeEngineUnavailable(e);
  }
  throw NativeEngineUnavailable(
    UnsupportedError('no $base build for this platform'),
  );
}

/// Looks [symbol] up in [library], raising [NativeEngineUnavailable] when it is
/// not there.
///
/// A library that loads but is missing a symbol is the same packaging fault as
/// one that does not load at all, and [openNativeLibrary] already promises to
/// report that as [NativeEngineUnavailable]. `lookupFunction` signals it with a
/// bare `ArgumentError`, which this codebase cannot tell apart from an FFI
/// allocation failure or a refused dictionary entry - `_staticFailureNote` in
/// `recover_controller.dart` is one example of that collision - so every lookup
/// goes through here and the caller gets one answer whichever way the build is
/// broken.
///
/// It has happened: the Apple builds shipped without these symbols at all. See
/// the note in `lib/modules/cpp/qunleashed_export.h`.
/// Takes the lookup as a callback rather than the symbol name because
/// `lookupFunction` will not accept a type variable for its native signature -
/// the analyzer requires both types to be written out at the call site.
F lookupNativeFunction<F extends Function>(F Function() lookup) {
  try {
    return lookup();
  } on ArgumentError catch (e) {
    throw NativeEngineUnavailable(e);
  }
}

/// Whether [library] was built from the C structs this app mirrors by hand.
///
/// [sizes] has, for each struct that crosses, the function that exports its size
/// and the bytes the Dart mirror expects. Nothing else notices a library from
/// another build: on Windows [openNativeLibrary] falls back to the system search
/// path, and one from there is read at the wrong offsets with no error at all -
/// Stop does nothing, or a wrong word is handed out as the answer.
///
/// Asked in release too, before the engine is given a pointer. False is for the
/// caller to report as an engine fault; it is logged here, with both numbers. A
/// library too old to export a size raises [NativeEngineUnavailable] like any
/// other missing symbol.
bool nativeSizesMatch(
  DynamicLibrary library,
  String tag,
  Map<String, int> sizes,
) {
  final wrong = [
    for (final MapEntry(key: symbol, value: mirrored) in sizes.entries)
      if (lookupNativeFunction(
            () => library.lookupFunction<Uint32 Function(), int Function()>(
              symbol,
            ),
          )()
          case final native when native != mirrored)
        '$symbol says $native bytes, the Dart mirror has $mirrored',
  ];
  if (wrong.isEmpty) return true;
  LogService.error(
    '[$tag] ABI mismatch, refusing to start the engine: ${wrong.join('; ')}',
  );
  return false;
}

// The libraries this app ships, one opener each.
//
// Named here rather than beside the feature that uses each one because
// [openNativeLibrary] is where the per-platform rules live, and a second copy
// of them is how one platform ends up loading a library a different way from
// the others. Knowing a library's base name is not knowing what it does.

/// The `qunleashed_mfkey32` library: mfkey32 + nested/static recovery entry
/// points (see `lib/modules/cpp/mfkey32`).
DynamicLibrary openMifareNativeLibrary() =>
    openNativeLibrary('qunleashed_mfkey32');

/// The `qunleashed_hardnested` library: the host-side hardnested attack
/// (see `lib/modules/cpp/hardnested`).
DynamicLibrary openHardnestedNativeLibrary() =>
    openNativeLibrary('qunleashed_hardnested');

/// The `qunleashed_faaccrack` library: SubGHz rolling-code seed recovery
/// (see `lib/modules/cpp/faaccrack`).
DynamicLibrary openFaaccrackNativeLibrary() =>
    openNativeLibrary('qunleashed_faaccrack');

/// The `qunleashed_ulcbrute` library: Ultralight-C counterfeit 3DES key
/// recovery (see `lib/modules/cpp/ulcbrute`).
DynamicLibrary openUlcbruteNativeLibrary() =>
    openNativeLibrary('qunleashed_ulcbrute');

/// A bundled native library, or a symbol in it, could not be loaded.
///
/// Distinct from a failure while running an engine: this one means the build is
/// missing a component, and nothing the user does will help.
class NativeEngineUnavailable implements Exception {
  const NativeEngineUnavailable(this.cause);

  final Object cause;

  @override
  String toString() => 'NativeEngineUnavailable: $cause';
}

/// The one place the app spawns a native engine's isolate.
///
/// Here rather than at each recoverer because the hazard is not obvious and has
/// already shipped once. A Dart closure captures the *context of the scope it is
/// written in*, not merely the variables it names - so a spawn written inline
/// beside a sibling closure carries whatever that closure holds. In
/// `NativeHardnestedRecoverer.recoverKey` the sibling was
/// `isCancelled: () => _stopping`, which reaches the RecoverController, which
/// holds a FlipperClient, which holds a Future. Futures cannot cross an isolate
/// boundary, so every single attack was rejected before any native code ran:
///
///   Illegal argument in isolate message: object is unsendable
///     - Library:'dart:async' Class: _Future
///     <- Instance of 'FlipperClient'
///     <- Instance of 'RecoverController'
///
/// reported to the user as "the engine failed". Hardnested was not slow; it
/// never started.
///
/// This function's scope holds its two parameters and no sibling closure, so
/// there is nothing else for the sent closure to drag along. Pass [body] as a
/// static tear-off and [payload] as something sendable, and add nothing else
/// here - an extra local with a closure over it would reintroduce the bug for
/// every caller at once.
///
/// Every spawn goes through it, including the recoverers whose signatures carry
/// no callback today and so cannot reach the hazard yet. That is the point: the
/// first one to gain an `onProgress` does not have to rediscover it. The one
/// native caller that does not appear here is `known_key_filter.dart`, which
/// runs its engine on the calling isolate and spawns nothing.
Future<R> spawnAttackIsolate<P, R>(R Function(P) body, P payload) async {
  // A port for the lines the spawned isolate cannot deliver itself, and the
  // reason this function is no longer a one-liner.
  //
  // `LogService.keptSink` is a static, statics are per-isolate, and the console
  // copy is a compile-time const that is false in release - so a line written
  // in the child goes nowhere at all in the builds where it is the only
  // evidence of what happened. Each engine had invented its own answer to that:
  // one threaded a diagnostic string back through its result record, one called
  // `LogService.error` in the child and lost it, one had no diagnostic. Solving
  // it here means the next engine writes `LogService.error` like anything else
  // and it arrives.
  final port = ReceivePort();
  final send = port.sendPort;
  final replay = port.listen((message) {
    // Kept at its own level through this isolate's fold, so a forwarded line
    // reaches the same telemetry as one written here - and is not printed
    // again, since the child printed it. The level survives the trip as its
    // index.
    final (int level, String body) = message as (int, String);
    LogService.relay(KeptLevel.values[level], body);
  });

  try {
    // Captured by the sent closure: [body] (a static tear-off), [payload]
    // (sendable, by this function's contract) and [send], which is a `SendPort`
    // and so sendable too. Nothing else, which is the property the rest of this
    // doc comment is about.
    return await Isolate.run(() {
      LogService.keptSink = (level, line) => send.send((level.index, line));
      try {
        return body(payload);
      } finally {
        // The isolate is about to end, but an engine that calls back into Dart
        // after returning would otherwise be writing to a closed port.
        LogService.keptSink = null;
      }
    });
  } finally {
    // After the await, so a line written in the child's own `finally` is still
    // delivered. `Isolate.run` has already waited for the body, and the port is
    // drained in order, so this cannot cut a pending line off.
    await replay.cancel();
    port.close();
  }
}
