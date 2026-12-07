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
  // The frame Restore gives the window back: its size and place when it is
  // neither maximized nor minimized. A window snapped to half the screen is
  // neither, so its snapped frame is the one kept, and the next run opens it
  // there.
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

// Keeps |placement| for the next run.
//
// Best effort, and silent: a registry that will not take it costs the next
// run its place and nothing more, and there is nobody to tell.
void SaveWindowPlacement(const WindowPlacement& placement);

// |frame| made to fit |area|: shrunk to it where it is larger, then moved
// wholly inside it.
RECT FitInto(const RECT& frame, const RECT& area);

// |frame| carried onto the monitor |hwnd| is on, when it is on another one:
// at the same place in that monitor's work area, scaled by the two monitors'
// DPI, and fitted into it.
//
// For a maximized window, whose restore frame Windows can move to another
// monitor without ever showing it there - Win+Shift+Arrow, or the monitor it
// was on unplugged - so no move reports it.
RECT OntoMonitorOf(HWND hwnd, const RECT& frame);

#endif  // RUNNER_WINDOW_PLACEMENT_H_
