# xterm.dart 4.0.0, patched

[xterm.dart](https://github.com/TerminalStudio/xterm.dart) 4.0.0, the last
release (February 2024), copied from pub.dev with its `LICENSE` and
`CHANGELOG.md`. Only `lib/` is kept; the example, tests and tooling are not.
Upstream has not released since, so a fix cannot arrive as a version bump.
To see every change at once, diff `lib/` against pub.dev's 4.0.0.

The CLI page (`lib/pages/tools/remote/cli/page.dart`) is its one user. The
changes below are what that page needed and could not reach through the
package's public API. Each is marked in the code with a `qUnleashed:` comment,
so `grep -rn "qUnleashed:" third_party/xterm` finds every one; the lines that
only pass a new callback along, and the imports, are not marked.

| File | Change | Why |
|---|---|---|
| `src/terminal_view.dart` | A finger asks for the keyboard when it lifts, not on tap-down; a selection is let go on lift, not on tap-down | A long-press opened the keyboard at 100 ms, the page shrank and jumped to the bottom, and the word was picked at 500 ms from text that had moved. Clearing a selection at 100 ms drew the output the page held for it, with the same effect. Unlike the tap-down, the lift does not reach the view when the tap goes to the terminal as mouse input, so the page sends no pointer input (`PointerInputs.none()`) |
| `src/terminal_view.dart` | `TerminalViewState.scrollSelectionBy` | The edge scroll below needs to move the view, and to know when it is already at the end |
| `src/ui/gesture/gesture_handler.dart` | A selection keeps the cell it began on, and scrolls while held at an edge | It kept a pixel, so it slid when the view scrolled; and it could not run past one screen |
| `src/ui/gesture/gesture_detector.dart` | `onDragEnd`, and a cancelled long-press ends like a lifted one | To stop the edge scroll when a drag ends, or the system takes a touch back |
| `src/ui/gesture/gesture_detector.dart` | A press clears the double-tap flag | A double-tap whose second press became a long-press or a drag left it set, and the next tap was not taken as one |
| `src/ui/render.dart` | A view scrolled up stays on its lines when the full scrollback drops its oldest | The text crawled up the screen while it was read or selected |
| `src/utils/circular_buffer.dart` | `trimStart` counts what it trims, and `trimmedCount` | After ESC[3J, which the Flipper's Ctrl+L sends, every selection was drawn and copied lines too far down |

The tests for these are in `test/xterm_patches_test.dart`.

The code keeps upstream's style. Upstream's analysis options were not carried
over, so this directory is excluded from `flutter analyze`, and
`check_format.sh` does not cover it, because it reads only `lib/` and `test/`.
