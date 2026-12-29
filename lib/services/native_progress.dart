// How a running native engine reports, and how it is stopped.
//
// Apart from `native.dart`, which exports it, because that file logs and so
// needs Flutter: `tool/hn_bench.dart` uses this one with plain `dart run`.
import 'dart:async';
import 'dart:ffi';

import 'package:ffi/ffi.dart';

/// The window a running native engine reports through, and the way to stop one.
///
/// Why it is polled shared memory and not an FFI callback, and why the C fields
/// are `volatile` and not `_Atomic`, is in
/// `lib/modules/cpp/hardnested/qunleashed_hn_progress.h`, which the other two
/// headers treat as the canonical account. This is only the layout; the allocation, the
/// timer that reads it and the Stop are [NativeProgressChannel]'s.
///
/// One Dart declaration for three C structs that stay separate.
/// `qunleashed_hn_progress` is the first three words; `struct
/// faaccrack_progress` and `struct ulcbrute_progress` are all four, and this
/// mirror is deliberately the longer shape. Under hardnested the fourth word is
/// slack the engine *cannot* reach - it only ever holds a pointer to the three
/// words its own header declares - so the extra four bytes are allocated and
/// never touched. Under the other two all four are live in the ABI, and each
/// library's exported size is checked against `sizeOf` before any result is
/// read, in release.
///
/// So adding a field here is free for hardnested and an ABI change for the
/// other two. `docs/adr/0015-hand-written-ffi-bindings.md` is the decision and
/// the alternatives; `test/native_struct_mirror_test.dart` and
/// `test/native_progress_layout_test.dart` are what hold it.
///
/// The per-field notes below say what is *shared*. Where the engines differ the
/// difference is called out, because `faaccrack.h` is explicit that these
/// semantics must not be carried across.
final class NativeProgress extends Struct {
  /// Engine -> caller. Completion in thousandths, 0..1000. What it is a
  /// fraction *of* differs - faaccrack's is the seed space handed out,
  /// ulcbrute's the one segment being searched, hardnested's the brute-force
  /// phase only - and on none does it mean anything before [started]. Each
  /// header says what its own covers.
  @Uint32()
  external int permille;

  /// Caller -> engine. Set non-zero to ask it to stop; no engine clears it.
  ///
  /// None stops instantly, and they are not comparable. faaccrack and ulcbrute
  /// read it within what each worker has claimed, which is milliseconds.
  /// hardnested reads it per block *once inside the brute force* and not at all
  /// during the phases before it - table decompression, nonce ingestion,
  /// candidate generation - so a stop during one of those waits it out. That
  /// has already reached a user as a button that greyed out while the attack
  /// carried on.
  @Uint32()
  external int abort;

  /// Engine -> caller. Latches once the engine begins publishing, so a caller
  /// can tell "nothing has begun" from "zero percent of something that has".
  /// Not a liveness signal, and not the same moment on each: faaccrack sets it
  /// before the workers launch, ulcbrute just after, hardnested when a
  /// percentage is first published - which is after those long early phases.
  @Uint32()
  external int started;

  /// Engine -> caller. Workers that actually started, which may be fewer than
  /// the count asked for.
  ///
  /// Zero means no count has been published, on any engine: hardnested never
  /// publishes one, and the other two publish at least 1 once the sweep begins -
  /// they sweep on the calling thread if no worker could be created. So zero is
  /// never "zero workers are sweeping", and nothing here has to know which
  /// engine filled the struct.
  @Uint32()
  external int threadsStarted;
}

/// One run's use of the window above: the memory, the timer that reads it, and
/// the way a Stop gets in.
///
/// One per call into an engine, never reused: no engine clears `abort`, and
/// `permille` and `started` belong to the search that wrote them. Make it, hand
/// [address] to the isolate the engine blocks in, and [dispose] it once that
/// isolate is done.
class NativeProgressChannel {
  /// Looks at the engine every [interval], which sets how fresh a bar is and
  /// how quickly a Stop lands.
  ///
  /// [onProgress] receives 0..1, not before the engine begins publishing, and
  /// only when the figure moved: a call is mostly a rebuild, and most looks read
  /// the thousandth the last one did. How often a page wants to redraw is the
  /// page's own question - see `ProgressThrottle`.
  ///
  /// [isCancelled] is asked on every look, before the engine has begun as well.
  NativeProgressChannel({
    required Duration interval,
    void Function(double fraction)? onProgress,
    bool Function()? isCancelled,
  }) {
    int? lastPermille;
    _poll = Timer.periodic(interval, (_) {
      final channel = _memory.ref;
      if (isCancelled?.call() ?? false) channel.abort = 1;
      if (onProgress == null || channel.started == 0) return;
      final permille = channel.permille;
      if (permille == lastPermille) return;
      lastPermille = permille;
      onProgress(permille / 1000);
    });
  }

  /// **Zeroed**: a stray `abort` would stop a search nobody stopped, and a stray
  /// `started` report one that has not begun.
  ///
  /// Allocated here rather than in the engine's isolate: this side has to read
  /// it while that one is blocked.
  final Pointer<NativeProgress> _memory = calloc<NativeProgress>();

  late final Timer _poll;

  /// Where the engine is to write. An address, because a `Pointer` cannot be
  /// sent to an isolate - and enough, because native memory is process-scoped.
  int get address => _memory.address;

  /// See [NativeProgress.threadsStarted]: 0 until the engine has said.
  int get threadsStarted => _memory.ref.threadsStarted;

  /// Ends the timer and frees the memory, so nothing here may be used after.
  ///
  /// Only once the engine has returned - it writes to this until then.
  void dispose() {
    _poll.cancel();
    calloc.free(_memory);
  }
}
