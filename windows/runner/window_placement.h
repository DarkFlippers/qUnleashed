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
  // maximized window is on now. A window snapped to half the screen counts as
  // neither, so its snapped frame is kept, and the next run opens an ordinary
  // window over that half.
  RECT frame;
  bool maximized;

  bool operator==(const WindowPlacement& other) const {
    return EqualRect(&frame, &other.frame) && maximized == other.maximized;
  }
};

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

// Keeps one window's placement for the next run: follows its frame while it
// is neither maximized nor minimized, and saves it with whether the window is
// maximized whenever either changes - a drag once, where it stops.
//
// Saved as it changes rather than at the close, so that a run that never
// closes its window - killed, crashed, or ended by a sign-out, which can end
// the process once WM_ENDSESSION returns - still leaves its last place
// behind. Nothing else here saves, so a window with no keeper keeps nothing:
// FlutterWindow::ShowFirst decides which runs get one.
class WindowPlacementKeeper {
 public:
  // Starts from |hwnd|'s frame as it is, before the window is first shown: a
  // window shown maximized reports only its maximized frame until it is
  // restored, and this is the frame Restore gives back.
  explicit WindowPlacementKeeper(HWND hwnd);

  // Every message the window gets, before Flutter's plugins answer any.
  void OnMessage(HWND hwnd, UINT message);

 private:
  // Between the start and the end of a move or resize the user is dragging.
  bool dragging_ = false;

  // The window's frame the last time it was neither maximized nor minimized.
  RECT restored_frame_{};

  // What was saved last, so that a message that changed nothing writes
  // nothing. A write the registry refused is not recorded, and the next
  // change tries again.
  std::optional<WindowPlacement> saved_;
};

#endif  // RUNNER_WINDOW_PLACEMENT_H_
