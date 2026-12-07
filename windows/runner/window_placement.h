#ifndef RUNNER_WINDOW_PLACEMENT_H_
#define RUNNER_WINDOW_PLACEMENT_H_

#include <windows.h>

#include <optional>

// Where the app's window was when the last run left it, kept in the registry
// from one run to the next.
//
// In physical pixels and screen coordinates, which is how Windows reports a
// window to a per-monitor DPI aware process (runner.exe.manifest). That is
// why this is the runner's to keep and not Dart's: `window_manager` turns
// every coordinate into logical pixels with the scale of whichever monitor the
// window is on at the time, and on two monitors scaled differently the same
// logical point is a different place on each. Kept in physical pixels, the
// window is created straight on the monitor it was left on, at that monitor's
// scale, with nothing converted.
struct WindowPlacement {
  // The window's frame the last time it was neither maximized nor minimized -
  // what Restore gives a maximized window back - carried onto the monitor a
  // maximized window is on now (OntoMonitorOf). A window snapped to half the
  // screen counts as neither, so its snapped frame is kept, and the next run
  // opens an ordinary window over that half.
  RECT frame;
  bool maximized;
};

bool operator==(const WindowPlacement& a, const WindowPlacement& b);

// Under HKEY_CURRENT_USER, named after Runner.rc's CompanyName and
// ProductName. The uninstaller deletes it along with the rest of the app's
// data (DeleteAppData in windows/packaging/qunleashed.iss), and
// test/window_placement_guard_test.dart holds the two to the same name.
inline constexpr wchar_t kWindowPlacementKey[] =
    L"Software\\com.darkflippers\\qUnleashed\\Window";

// The placement the last run saved, moved wholly onto the monitor it overlaps.
//
// Empty when nothing was saved, when what was saved is not a frame worth
// putting back, or when no monitor overlaps it any more - one unplugged since,
// or a resolution lowered - and the window then opens where it always did.
std::optional<WindowPlacement> LoadWindowPlacement();

// Keeps |placement| for the next run, and says whether the registry took all
// of it.
//
// Silent: a registry that will not take it costs the next run its place and
// nothing more, and there is nobody to tell.
bool SaveWindowPlacement(const WindowPlacement& placement);

// |frame| made to fit |area|: shrunk to it where it is larger, then moved
// wholly inside it.
RECT FitInto(const RECT& frame, const RECT& area);

// |frame| carried onto the monitor |hwnd| is on, when it is on another one:
// at the same place relative to that monitor's work area, scaled by the two
// monitors' DPI, and fitted into it. A |frame| on no monitor any more - the
// one it was on unplugged - is only fitted into the new one, unscaled.
//
// For a maximized window: while it is maximized no message reports its
// restore frame, so when it is carried to another monitor - Win+Shift+Arrow,
// or its monitor unplugged - the frame last seen is still on the old one.
RECT OntoMonitorOf(HWND hwnd, const RECT& frame);

#endif  // RUNNER_WINDOW_PLACEMENT_H_
