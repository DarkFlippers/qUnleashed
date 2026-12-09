// The changes carried in `third_party/xterm`, each against the behaviour it
// replaced. Its README lists them; #594 is why they exist.
//
// These drive `TerminalView` directly rather than through the CLI page, so a
// failure names the patch and not the page around it.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';
// Not exported; the patches live inside it.
import 'package:xterm/src/ui/render.dart' show RenderTerminal;

/// A terminal holding [lines] numbered lines, `line 0` first.
Terminal _terminalWith(int lines, {int maxLines = 1000}) {
  final terminal = Terminal(maxLines: maxLines);
  for (var i = 0; i < lines; i++) {
    terminal.write('line $i\r\n');
  }
  return terminal;
}

class _Harness {
  _Harness(this.terminal);

  final Terminal terminal;
  final controller = TerminalController();
  final scroll = ScrollController();
  final focus = FocusNode();

  Future<void> pump(WidgetTester tester, {bool hardwareKeyboardOnly = false}) {
    addTearDown(controller.dispose);
    addTearDown(scroll.dispose);
    addTearDown(focus.dispose);
    return tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 300,
            child: TerminalView(
              terminal,
              controller: controller,
              scrollController: scroll,
              focusNode: focus,
              hardwareKeyboardOnly: hardwareKeyboardOnly,
              textStyle: const TerminalStyle(fontSize: 10),
            ),
          ),
        ),
      ),
    );
  }

  RenderTerminal render(WidgetTester tester) =>
      tester.state<TerminalViewState>(find.byType(TerminalView)).renderTerminal;

  /// The text of the line drawn at the top of the view.
  String topLine(WidgetTester tester) {
    final row = render(tester).getCellOffset(const Offset(1, 1)).y;
    return terminal.buffer.lines[row].toString().trim();
  }
}

/// A finger on a word halfway down a full view at its bottom, held into a
/// long-press. On a word: a long-press on blank cells selects nothing, and
/// there is nothing to carry past an edge.
Future<(_Harness, TestGesture, Rect)> _holdWord(WidgetTester tester) async {
  final h = _Harness(_terminalWith(200));
  await h.pump(tester);
  await tester.pump();
  final box = tester.getRect(find.byType(TerminalView));
  final gesture = await tester.startGesture(
    Offset(box.left + 8, box.center.dy),
    kind: PointerDeviceKind.touch,
  );
  await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
  return (h, gesture, box);
}

void main() {
  group('A finger asks for the keyboard on lift', () {
    // Upstream asked on tap-down, which fires 100 ms into a press that is
    // held. The keyboard came up under a long-press, the page shrank and
    // scrolled to the bottom, and the word was picked at 500 ms from text
    // that had moved.
    testWidgets('a long-press selects without bringing the keyboard up', (
      tester,
    ) async {
      final h = _Harness(_terminalWith(5));
      await h.pump(tester);

      await tester.longPressAt(
        tester.getTopLeft(find.byType(TerminalView)) + const Offset(8, 8),
      );
      await tester.pump();

      expect(h.controller.selection, isNotNull);
      expect(h.focus.hasFocus, isFalse);
      expect(tester.testTextInput.hasAnyClients, isFalse);
    });

    testWidgets('a tap still brings it up', (tester) async {
      final h = _Harness(_terminalWith(5));
      await h.pump(tester);

      await tester.tap(find.byType(TerminalView));
      await tester.pump();

      expect(h.focus.hasFocus, isTrue);
      expect(tester.testTextInput.hasAnyClients, isTrue);
      await tester.pump(kDoubleTapTimeout);
    });

    testWidgets('a tap that clears a selection does not', (tester) async {
      final h = _Harness(_terminalWith(5));
      await h.pump(tester);
      h.controller.setSelection(
        h.terminal.buffer.createAnchor(0, 0),
        h.terminal.buffer.createAnchor(4, 0),
      );

      await tester.tap(find.byType(TerminalView));
      await tester.pump();

      expect(h.controller.selection, isNull);
      expect(h.focus.hasFocus, isFalse);
      await tester.pump(kDoubleTapTimeout);
    });

    // On a page that holds its output while text is selected, a selection
    // gone for a moment draws that output under the long-press, which then
    // picks its word from text that moved.
    testWidgets('a long-press over a selection replaces it, never letting go', (
      tester,
    ) async {
      final h = _Harness(_terminalWith(5));
      await h.pump(tester);
      h.controller.setSelection(
        h.terminal.buffer.createAnchor(0, 0),
        h.terminal.buffer.createAnchor(4, 0),
      );
      var letGo = false;
      h.controller.addListener(() {
        if (h.controller.selection == null) letGo = true;
      });

      final line = h.render(tester).lineHeight;
      await tester.longPressAt(
        tester.getTopLeft(find.byType(TerminalView)) + Offset(8, line * 2.5),
      );
      await tester.pump();

      expect(letGo, isFalse);
      expect(h.controller.selection!.normalized.begin.y, 2);
    });

    // The flag below is cleared on every press, which must not clear it
    // between the two presses of a double-tap: the lift of the second would
    // then let go of the word the second picked.
    for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
      testWidgets('a double-tap keeps the word it picked ($kind)', (
        tester,
      ) async {
        final h = _Harness(_terminalWith(5));
        await h.pump(
          tester,
          hardwareKeyboardOnly: kind != PointerDeviceKind.touch,
        );
        final at =
            tester.getTopLeft(find.byType(TerminalView)) + const Offset(8, 4);

        await tester.tapAt(at, kind: kind);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tapAt(at, kind: kind);
        await tester.pump(kDoubleTapTimeout);

        final selection = h.controller.selection!.normalized;
        expect(selection.begin, const CellOffset(0, 0));
        expect(selection.end.y, 0);
      });
    }

    // The second press of a double-tap that turned into a long-press never
    // lifted as a tap, and upstream then took the next tap's lift for the end
    // of the double-tap - so the tap that should let the selection go did
    // nothing.
    testWidgets('a tap after a double-tap held into a long-press lets go', (
      tester,
    ) async {
      final h = _Harness(_terminalWith(5));
      await h.pump(tester);
      final at =
          tester.getTopLeft(find.byType(TerminalView)) + const Offset(8, 4);

      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 50));
      final second = await tester.startGesture(at);
      // Before a long-press could have: only a double-tap selects by now.
      await tester.pump(const Duration(milliseconds: 150));
      expect(h.controller.selection, isNotNull, reason: 'a double-tap');
      await tester.pump(kLongPressTimeout);
      await second.up();
      await tester.pump(kDoubleTapTimeout);
      expect(h.controller.selection, isNotNull, reason: 'the setup');

      await tester.tapAt(at);
      await tester.pump(kDoubleTapTimeout);

      expect(h.controller.selection, isNull);
    });

    testWidgets('a click after a double-click dragged lets go', (tester) async {
      final h = _Harness(_terminalWith(5));
      await h.pump(tester, hardwareKeyboardOnly: true);
      final at =
          tester.getTopLeft(find.byType(TerminalView)) + const Offset(8, 4);

      await tester.tapAt(at, kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 50));
      // Held past the tap-down before it moves: a quick drag wins before the
      // second press is ever taken for a double-tap.
      final second = await tester.startGesture(
        at,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump(const Duration(milliseconds: 150));
      expect(h.controller.selection, isNotNull, reason: 'a double-click');
      await second.moveBy(const Offset(30, 0));
      await tester.pump();
      await second.up();
      await tester.pump(kDoubleTapTimeout);
      expect(h.controller.selection, isNotNull, reason: 'the setup');

      await tester.tapAt(at, kind: PointerDeviceKind.mouse);
      await tester.pump(kDoubleTapTimeout);

      expect(h.controller.selection, isNull);
    });

    // A press held still and then dragged never lifts as a tap, and
    // Ctrl+Shift+C after it needs the focus the press gave. A view that also
    // takes a soft keyboard - a tablet with a mouse - is the one where a mouse
    // could have been made to wait.
    testWidgets('a mouse press focuses on the way down', (tester) async {
      final h = _Harness(_terminalWith(5));
      await h.pump(tester);

      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(TerminalView)),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump(const Duration(milliseconds: 150));

      expect(h.focus.hasFocus, isTrue);
      await gesture.up();
      await tester.pump(kDoubleTapTimeout);
    });
  });

  group('A selection being dragged', () {
    testWidgets('keeps the cell it began on while the view scrolls', (
      tester,
    ) async {
      final h = _Harness(_terminalWith(200));
      await h.pump(tester);
      h.scroll.jumpTo(0);
      await tester.pump();
      final origin = tester.getTopLeft(find.byType(TerminalView));
      final line = h.render(tester).lineHeight;

      // Down on line 2, then the view moves ten lines, as the wheel would.
      final gesture = await tester.startGesture(
        origin + Offset(4, line * 2.5),
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveBy(const Offset(30, 0));
      await tester.pump();
      h.scroll.jumpTo(line * 10);
      await tester.pump();
      await gesture.moveBy(const Offset(10, 0));
      await tester.pump();

      final selection = h.controller.selection!.normalized;
      expect(selection.begin.y, 2);
      await gesture.up();
    });

    testWidgets('scrolls on while it is held past the bottom edge', (
      tester,
    ) async {
      final h = _Harness(_terminalWith(200));
      await h.pump(tester);
      h.scroll.jumpTo(0);
      await tester.pump();
      final box = tester.getRect(find.byType(TerminalView));

      final gesture = await tester.startGesture(
        box.topLeft + const Offset(4, 4),
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveBy(const Offset(20, 20));
      await gesture.moveTo(box.bottomLeft + const Offset(20, 30));
      await tester.pump(const Duration(milliseconds: 600));

      final visibleRows = (box.height / h.render(tester).lineHeight).floor();
      expect(h.scroll.offset, greaterThan(0));
      expect(
        h.controller.selection!.normalized.end.y,
        greaterThan(visibleRows),
        reason: 'the selection ran past the first screen',
      );

      await gesture.up();
      final stopped = h.scroll.offset;
      await tester.pump(const Duration(milliseconds: 300));
      expect(h.scroll.offset, stopped, reason: 'and stops when let go');
    });

    testWidgets('a finger held on the top row scrolls up', (tester) async {
      final (h, gesture, box) = await _holdWord(tester);
      final bottom = h.scroll.position.maxScrollExtent;
      await gesture.moveTo(box.topLeft + const Offset(8, 2));
      await tester.pump(const Duration(milliseconds: 600));

      expect(h.scroll.offset, lessThan(bottom));
      await gesture.up();
      final stopped = h.scroll.offset;
      await tester.pump(const Duration(milliseconds: 300));
      expect(h.scroll.offset, stopped, reason: 'and stops when it lifts');
    });
  });

  // A long-press picks a word, and dragging it on carries whole words, as
  // a mouse drag carries single cells.
  testWidgets('a finger carries whole words', (tester) async {
    final (h, gesture, _) = await _holdWord(tester);
    final line = h.render(tester).lineHeight;
    await gesture.moveBy(Offset(0, line * 2));
    await tester.pump();

    // `line N`: the word ends after its fourth cell, wherever the finger is
    // in it.
    expect(h.controller.selection!.normalized.end.x, 4);
    await gesture.up();
    await tester.pump();
  });

  group('An edge scroll', () {
    // The system takes a touch back - a call, the app switcher - and the
    // long-press ends with no up.
    testWidgets('stops when the system cancels the touch', (tester) async {
      final (h, gesture, box) = await _holdWord(tester);
      final bottom = h.scroll.position.maxScrollExtent;
      await gesture.moveTo(box.topLeft + const Offset(8, 2));
      await tester.pump(const Duration(milliseconds: 200));
      expect(h.scroll.offset, lessThan(bottom), reason: 'it was scrolling');

      await gesture.cancel();
      final stopped = h.scroll.offset;
      await tester.pump(const Duration(milliseconds: 300));

      expect(h.scroll.offset, stopped);
    });

    testWidgets('stops when the selection is let go under the finger', (
      tester,
    ) async {
      final (h, gesture, box) = await _holdWord(tester);
      await gesture.moveTo(box.topLeft + const Offset(8, 2));
      await tester.pump(const Duration(milliseconds: 200));

      h.controller.clearSelection();
      final stopped = h.scroll.offset;
      await tester.pump(const Duration(milliseconds: 300));

      expect(h.controller.selection, isNull, reason: 'and is not put back');
      expect(h.scroll.offset, stopped);
      await gesture.up();
      await tester.pump();
    });

    // Where a page that holds its output keeps the view while text is
    // selected. Setting the same selection again on every tick relaid the
    // view out for nothing.
    testWidgets('does nothing at the end of the scrollback', (tester) async {
      final (h, gesture, box) = await _holdWord(tester);
      // On a word, as the prompt is: over blank cells nothing is set again
      // either way.
      h.terminal.write('>: info');
      await tester.pump();
      await gesture.moveTo(box.bottomLeft + const Offset(8, -2));
      await tester.pump(const Duration(milliseconds: 100));
      var notified = 0;
      h.controller.addListener(() => notified++);

      await tester.pump(const Duration(milliseconds: 300));

      expect(h.controller.selection, isNotNull, reason: 'still selecting');
      expect(notified, 0);
      await gesture.up();
      await tester.pump();
    });

    // A finger held still reports a pixel or two of movement, and the top
    // row is the finger's edge zone.
    testWidgets('waits for a finger to have moved a line', (tester) async {
      final h = _Harness(_terminalWith(200));
      await h.pump(tester);
      await tester.pump();
      final before = h.scroll.offset;
      final gesture = await tester.startGesture(
        tester.getTopLeft(find.byType(TerminalView)) + const Offset(8, 3),
        kind: PointerDeviceKind.touch,
      );
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      await gesture.moveBy(const Offset(1, 1));
      await tester.pump(const Duration(milliseconds: 600));

      expect(h.controller.selection, isNotNull);
      expect(h.scroll.offset, before);
      await gesture.up();
      await tester.pump();
    });
  });

  // Upstream left the offset where it was as the full scrollback dropped its
  // oldest line, so everything under it moved up a line per new one.
  testWidgets('a view scrolled up stays on its lines as the scrollback trims', (
    tester,
  ) async {
    final h = _Harness(_terminalWith(150, maxLines: 100));
    await h.pump(tester);
    final line = h.render(tester).lineHeight;
    h.scroll.jumpTo(line * 20);
    await tester.pump();
    final before = h.topLine(tester);

    for (var i = 150; i < 160; i++) {
      h.terminal.write('line $i\r\n');
    }
    await tester.pump();

    expect(h.topLine(tester), before);
  });

  // ESC[3J - which the Flipper's own Ctrl+L sends - moved the start without
  // counting it, so every line left behind kept its old index and a selection
  // was drawn that many lines too far down.
  test('a line keeps its index after the scrollback is erased', () {
    final terminal = Terminal(maxLines: 1000);
    terminal.resize(40, 10);
    for (var i = 0; i < 50; i++) {
      terminal.write('line $i\r\n');
    }

    terminal.write('\x1b[3J');

    final buffer = terminal.buffer;
    expect(buffer.height, 10);
    final anchor = buffer.createAnchor(0, 3);
    expect(anchor.offset.y, 3);
    expect(buffer.lines[3].index, 3);
  });
}
