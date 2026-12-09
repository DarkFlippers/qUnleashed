import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:xterm/src/core/buffer/cell_offset.dart';
import 'package:xterm/src/core/mouse/button.dart';
import 'package:xterm/src/core/mouse/button_state.dart';
import 'package:xterm/src/terminal_view.dart';
import 'package:xterm/src/ui/controller.dart';
import 'package:xterm/src/ui/gesture/gesture_detector.dart';
import 'package:xterm/src/ui/pointer_input.dart';
import 'package:xterm/src/ui/render.dart';

class TerminalGestureHandler extends StatefulWidget {
  const TerminalGestureHandler({
    super.key,
    required this.terminalView,
    required this.terminalController,
    this.child,
    this.onTapUp,
    this.onSingleTapUp,
    this.onTapDown,
    this.onSecondaryTapDown,
    this.onSecondaryTapUp,
    this.onTertiaryTapDown,
    this.onTertiaryTapUp,
    this.readOnly = false,
  });

  final TerminalViewState terminalView;

  final TerminalController terminalController;

  final Widget? child;

  final GestureTapUpCallback? onTapUp;

  final GestureTapUpCallback? onSingleTapUp;

  final GestureTapDownCallback? onTapDown;

  final GestureTapDownCallback? onSecondaryTapDown;

  final GestureTapUpCallback? onSecondaryTapUp;

  final GestureTapDownCallback? onTertiaryTapDown;

  final GestureTapUpCallback? onTertiaryTapUp;

  final bool readOnly;

  @override
  State<TerminalGestureHandler> createState() => _TerminalGestureHandlerState();
}

class _TerminalGestureHandlerState extends State<TerminalGestureHandler> {
  TerminalViewState get terminalView => widget.terminalView;

  RenderTerminal get renderTerminal => terminalView.renderTerminal;

  @override
  Widget build(BuildContext context) {
    return TerminalGestureDetector(
      child: widget.child,
      onTapUp: widget.onTapUp,
      onSingleTapUp: onSingleTapUp,
      onTapDown: onTapDown,
      onSecondaryTapDown: onSecondaryTapDown,
      onSecondaryTapUp: onSecondaryTapUp,
      onTertiaryTapDown: onSecondaryTapDown,
      onTertiaryTapUp: onSecondaryTapUp,
      onLongPressStart: onLongPressStart,
      onLongPressMoveUpdate: onLongPressMoveUpdate,
      onLongPressUp: onLongPressUp,
      onDragStart: onDragStart,
      onDragUpdate: onDragUpdate,
      onDragEnd: onDragEnd,
      onDoubleTapDown: onDoubleTapDown,
    );
  }

  bool get _shouldSendTapEvent =>
      !widget.readOnly &&
      widget.terminalController.shouldSendPointerInput(PointerInput.tap);

  void _tapDown(
    GestureTapDownCallback? callback,
    TapDownDetails details,
    TerminalMouseButton button, {
    bool forceCallback = false,
  }) {
    // Check if the terminal should and can handle the tap down event.
    var handled = false;
    if (_shouldSendTapEvent) {
      handled = renderTerminal.mouseEvent(
        button,
        TerminalMouseButtonState.down,
        details.localPosition,
      );
    }
    // If the event was not handled by the terminal, use the supplied callback.
    if (!handled || forceCallback) {
      callback?.call(details);
    }
  }

  void _tapUp(
    GestureTapUpCallback? callback,
    TapUpDetails details,
    TerminalMouseButton button, {
    bool forceCallback = false,
  }) {
    // Check if the terminal should and can handle the tap up event.
    var handled = false;
    if (_shouldSendTapEvent) {
      handled = renderTerminal.mouseEvent(
        button,
        TerminalMouseButtonState.up,
        details.localPosition,
      );
    }
    // If the event was not handled by the terminal, use the supplied callback.
    if (!handled || forceCallback) {
      callback?.call(details);
    }
  }

  void onTapDown(TapDownDetails details) {
    // onTapDown is special, as it will always call the supplied callback.
    // The TerminalView depends on it to bring the terminal into focus.
    _tapDown(
      widget.onTapDown,
      details,
      TerminalMouseButton.left,
      forceCallback: true,
    );
  }

  void onSingleTapUp(TapUpDetails details) {
    _tapUp(widget.onSingleTapUp, details, TerminalMouseButton.left);
  }

  void onSecondaryTapDown(TapDownDetails details) {
    _tapDown(widget.onSecondaryTapDown, details, TerminalMouseButton.right);
  }

  void onSecondaryTapUp(TapUpDetails details) {
    _tapUp(widget.onSecondaryTapUp, details, TerminalMouseButton.right);
  }

  void onTertiaryTapDown(TapDownDetails details) {
    _tapDown(widget.onTertiaryTapDown, details, TerminalMouseButton.middle);
  }

  void onTertiaryTapUp(TapUpDetails details) {
    _tapUp(widget.onTertiaryTapUp, details, TerminalMouseButton.right);
  }

  void onDoubleTapDown(TapDownDetails details) {
    renderTerminal.selectWord(details.localPosition);
  }

  // qUnleashed: the long-press and drag callbacks from here down go through
  // the selection below, rather than keeping the pixel they began on.

  void onLongPressStart(LongPressStartDetails details) {
    _beginSelection(details.localPosition, finger: true);
    renderTerminal.selectWord(details.localPosition);
  }

  void onLongPressMoveUpdate(LongPressMoveUpdateDetails details) {
    _extendSelection(details.localPosition);
  }

  void onLongPressUp() => _endSelection();

  void onDragStart(DragStartDetails details) {
    final mouse = details.kind == PointerDeviceKind.mouse;
    _beginSelection(details.localPosition, finger: !mouse);
    mouse
        ? renderTerminal.selectCharacters(details.localPosition)
        : renderTerminal.selectWord(details.localPosition);
  }

  void onDragUpdate(DragUpdateDetails details) {
    _extendSelection(details.localPosition);
  }

  void onDragEnd() => _endSelection();

  // qUnleashed: upstream's selection drag kept the pixel the drag began on.
  // The view can scroll under a selection while it is being made - by the
  // wheel, or by the edge scroll below - and that pixel then named another
  // line, so the start of the selection slid with the text. The cell it began
  // on does not.

  /// The cell the selection began on.
  CellOffset? _selectionStart;

  /// Where the pointer is now, in this widget's own coordinates.
  Offset? _selectionPointer;

  /// Whether the pointer is a finger, which selects whole words, and scrolls
  /// from inside the edge rows as well as past them: the edge of the view is
  /// often the edge of the screen, and a finger covers the row it is on. A
  /// mouse selects single cells.
  bool _selectingWithFinger = false;

  /// Where the pointer was when the selection began.
  Offset? _selectionOrigin;

  /// Whether the pointer has been a line away from where the selection
  /// began, which a finger must be before an edge scrolls.
  ///
  /// A finger's edge zone is the edge row itself, and a finger held still
  /// reports a pixel or two of movement: without this, a word picked on the
  /// top row set the view scrolling.
  bool _edgeScrollArmed = false;

  /// Scrolls while the pointer is held at or past an edge, so a selection can
  /// run longer than one screen.
  Timer? _edgeScroll;

  static const _edgeScrollTick = Duration(milliseconds: 60);

  /// The most lines one tick scrolls, reached a few rows past the edge.
  static const _edgeScrollMaxLines = 10;

  void _beginSelection(Offset pointer, {required bool finger}) {
    _stopEdgeScroll();
    _selectionStart = renderTerminal.getCellOffset(pointer);
    _selectionPointer = pointer;
    _selectionOrigin = pointer;
    _selectingWithFinger = finger;
    _edgeScrollArmed = !finger;
  }

  void _extendSelection(Offset pointer) {
    _selectionPointer = pointer;
    final origin = _selectionOrigin;
    if (origin != null &&
        (pointer.dy - origin.dy).abs() >= renderTerminal.lineHeight) {
      _edgeScrollArmed = true;
    }
    _applySelection();
    if (_edgeScrollLines() == 0) {
      _stopEdgeScroll();
    } else {
      _edgeScroll ??= Timer.periodic(_edgeScrollTick, (_) => _edgeScrollStep());
    }
  }

  void _applySelection() {
    final start = _selectionStart;
    final pointer = _selectionPointer;
    if (start == null || pointer == null) return;
    // The middle of the start cell, where it is drawn now.
    final from = renderTerminal.getOffset(start) +
        renderTerminal.cellSize.center(Offset.zero);
    _selectingWithFinger
        ? renderTerminal.selectWord(from, pointer)
        : renderTerminal.selectCharacters(from, pointer);
  }

  /// Lines to scroll per tick: negative up, positive down, zero when the
  /// pointer is away from both edges.
  int _edgeScrollLines() {
    final pointer = _selectionPointer;
    if (pointer == null || !mounted || !_edgeScrollArmed) return 0;
    final line = renderTerminal.lineHeight;
    final height = renderTerminal.size.height;
    final zone = _selectingWithFinger ? line : 0.0;
    final double depth;
    if (pointer.dy < zone) {
      depth = zone - pointer.dy;
    } else if (pointer.dy > height - zone) {
      depth = pointer.dy - (height - zone);
    } else {
      return 0;
    }
    final lines = (1 + depth ~/ line).clamp(1, _edgeScrollMaxLines);
    return pointer.dy < zone ? -lines : lines;
  }

  void _edgeScrollStep() {
    final lines = _edgeScrollLines();
    // A selection let go while the pointer is still down - copied from the
    // key row, or let go from the page's Paused bar - is not put back by the
    // next tick. The pointer's next move does put it back.
    if (lines == 0 || widget.terminalController.selection == null) {
      _stopEdgeScroll();
      return;
    }
    // At the end of the scrollback there is nothing to move: setting the same
    // selection again relaid out the view on every tick.
    if (terminalView.scrollSelectionBy(lines * renderTerminal.lineHeight)) {
      _applySelection();
    }
  }

  void _endSelection() {
    _stopEdgeScroll();
    _selectionStart = null;
    _selectionPointer = null;
    _selectionOrigin = null;
  }

  void _stopEdgeScroll() {
    _edgeScroll?.cancel();
    _edgeScroll = null;
  }

  @override
  void dispose() {
    _stopEdgeScroll();
    super.dispose();
  }
}
