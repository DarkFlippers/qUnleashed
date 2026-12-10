import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:super_native_extensions/raw_drag_drop.dart' as raw;

import '../../../services/guarded.dart';

/// Builds [child] inside [wrap] when files can be dragged into and out of
/// the app on this machine, and [child] alone until that is known and when
/// they cannot.
///
/// super_drag_and_drop never learns whether its native contexts were set up.
/// Its widgets ask for them from `DropFormatRegistry._updateIfNeeded` and
/// `_initializeIfNeeded`, both `void async` with nothing awaiting them, so
/// where that fails each error goes to the zone uncaught, Sentry records it
/// as fatal, and drag and drop does nothing for the rest of the run. On some
/// Windows 11 machines irondash refuses the drop context with "invalid thread"
/// (QUNLEASHED-38); the library keeps the Dart half of it anyway, so its
/// format registration is refused natively with "context not found"
/// (QUNLEASHED-37); and the drag context fails the same thread check
/// (QUNLEASHED-3C). irondash compares against the thread that loaded its DLL,
/// and why that differs there is not known. #637.
///
/// So the contexts are set up here first, once a run, under [guarded]: one
/// labelled error a run instead of three kinds of fatal one, and no drop
/// region or drag source where setting up a context failed. Not every way
/// drag and drop can fail is seen: on Android and Windows the native side
/// attaches to the window after the context is made, and logs a failure there
/// rather than returning it.
class DragAndDropGate extends StatefulWidget {
  const DragAndDropGate({super.key, required this.wrap, required this.child});

  /// The drag-and-drop widgets, around the child it is handed.
  final Widget Function(Widget child) wrap;
  final Widget child;

  @override
  State<DragAndDropGate> createState() => _DragAndDropGateState();
}

class _DragAndDropGateState extends State<DragAndDropGate> {
  /// Keeps the child's state across the one switch from bare to wrapped,
  /// which comes when the set-up answers.
  final _child = GlobalKey();

  @override
  void initState() {
    super.initState();
    _setUp();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: _works,
    builder: (context, works, child) => works ? widget.wrap(child!) : child!,
    child: KeyedSubtree(key: _child, child: widget.child),
  );
}

/// True once both contexts are set up: false until then, and for good when
/// they could not be.
///
/// Shared by every gate, because the library holds one of each context. And
/// asked once, because it keeps the one it made even when setting it up
/// failed: a second ask does not reach the platform, it returns that context
/// as if it worked.
final _works = ValueNotifier(false);
var _asked = false;
Future<void> Function() _platform = _contexts;

void _setUp() {
  if (_asked) return;
  _asked = true;
  unawaited(
    guarded('[FileManager] set up drag and drop', () async {
      await _platform();
      _works.value = true;
    }),
  );
}

/// Both, because each kind of widget asks for both - a drop region for the
/// drag context as well, a drag source for the drop context - and any ask the
/// gate has not made first is one nothing catches.
Future<void> _contexts() async {
  await raw.DropContext.instance();
  await raw.DragContext.instance();
}

/// Forgets what was found. Given [works] true, that is the answer and nothing
/// is asked; otherwise the next gate asks [platform] in place of the native
/// set-up. Only the gate's own ask is replaced: the drop regions and drag
/// sources it builds still ask the library for the real contexts.
@visibleForTesting
void debugResetDragAndDrop({
  bool works = false,
  Future<void> Function()? platform,
}) {
  _works.value = works;
  _asked = works;
  _platform = platform ?? _contexts;
}
