import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:super_native_extensions/raw_drag_drop.dart' as raw;

import '../../../services/guarded.dart';

/// Builds [child] inside [enabled] when files can be dragged into and out of
/// the app on this machine, and [child] alone until that is known and when
/// they cannot.
///
/// super_drag_and_drop does not ask. Its widgets set the native contexts up
/// from a `void async` that nothing awaits, so where that fails the errors
/// reach the zone, which reports them as fatal, and drag and drop does nothing
/// for the rest of the run. On some Windows 11 machines irondash refuses the
/// drop context with "invalid thread" (QUNLEASHED-38), the half-built context
/// the library kept then refuses the format registration (QUNLEASHED-37), and
/// the drag context fails the same check (QUNLEASHED-3C). Why the thread
/// differs there is not known. #637.
///
/// So the contexts are set up here first, once a run, under [guarded]: one
/// labelled issue instead of three fatal ones, and no drop region or drag
/// source on a machine where they would not work.
class DragAndDropGate extends StatefulWidget {
  const DragAndDropGate({
    super.key,
    required this.enabled,
    required this.child,
  });

  /// The drag-and-drop widgets, around the child it is handed.
  final Widget Function(Widget child) enabled;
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
  Widget build(BuildContext context) => ValueListenableBuilder<bool?>(
    valueListenable: _works,
    builder: (context, works, _) {
      final child = KeyedSubtree(key: _child, child: widget.child);
      return works == true ? widget.enabled(child) : child;
    },
  );
}

/// True once the contexts are set up, false when they could not be, and null
/// until the first gate has asked.
///
/// Process-wide because the contexts are. The library keeps each one, a
/// failed one included, so asking it again would not ask the platform again.
final _works = ValueNotifier<bool?>(null);
var _asked = false;
Future<void> Function() _platform = _contexts;

void _setUp() {
  if (_asked) return;
  _asked = true;
  unawaited(
    guarded('[FileManager] set up drag and drop', () async {
      await _platform();
      _works.value = true;
    }, onFailure: (_) => _works.value = false),
  );
}

/// Both, because each kind of widget needs both: a drop region sets up the
/// drag context as well, and a drag source the drop context.
Future<void> _contexts() async {
  await raw.DropContext.instance();
  await raw.DragContext.instance();
}

/// Forgets what was found. [works] says it in advance; [platform] replaces the
/// native contexts for the next gate to set up.
@visibleForTesting
void debugResetDragAndDrop({bool? works, Future<void> Function()? platform}) {
  _works.value = works;
  _asked = works != null;
  _platform = platform ?? _contexts;
}
