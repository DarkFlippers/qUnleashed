#include "window_placement.h"

#include <flutter_windows.h>

#include <algorithm>

namespace {

// The whole placement in one value, so that a write either lands whole or
// leaves the last one as it was.
constexpr wchar_t kValueName[] = L"Placement";

// Signed: a monitor to the left of or above the main one has negative
// coordinates.
struct StoredPlacement {
  LONG left;
  LONG top;
  LONG width;
  LONG height;
  LONG maximized;
};

// Narrower or shorter than this is a value written by hand, or a window
// dragged down to little more than its title bar: neither is worth putting
// back, and the window opens at the default instead.
constexpr LONG kSmallestEdge = 100;

// Past this a coordinate is on no desktop Windows can put together, and adding
// a width to it could overflow.
constexpr LONG kFarthest = 1 << 16;

bool IsCoordinate(LONG value) {
  return value >= -kFarthest && value <= kFarthest;
}

bool IsEdge(LONG value) {
  return value >= kSmallestEdge && value <= kFarthest;
}

// |frame| made to fit |area|: shrunk to it where it is larger, then moved
// wholly inside it.
RECT FitInto(const RECT& frame, const RECT& area) {
  const LONG width =
      std::min(frame.right - frame.left, area.right - area.left);
  const LONG height =
      std::min(frame.bottom - frame.top, area.bottom - area.top);
  const LONG left = std::clamp(frame.left, area.left, area.right - width);
  const LONG top = std::clamp(frame.top, area.top, area.bottom - height);
  return RECT{left, top, left + width, top + height};
}

// Where a window's frame can be on |monitor|: its work area, which leaves out
// the taskbar, widened by the window's sizing frame, which takes in the
// resize border Windows 10 and 11 keep invisible on a window's left, right
// and bottom. A window's frame includes that border, so one left flush
// against the edge of the work area has its frame that far outside it, and
// fitted to the bare work area it would come back that far in from the edge.
//
// Empty for no monitor.
std::optional<RECT> FrameArea(HMONITOR monitor) {
  MONITORINFO info{};
  info.cbSize = sizeof(info);
  if (monitor == nullptr || !GetMonitorInfoW(monitor, &info)) {
    return std::nullopt;
  }
  const UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  const int padding = GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
  const int side = GetSystemMetricsForDpi(SM_CXSIZEFRAME, dpi) + padding;
  const int bottom = GetSystemMetricsForDpi(SM_CYSIZEFRAME, dpi) + padding;
  RECT area = info.rcWork;
  area.left -= side;
  area.right += side;
  area.bottom += bottom;
  return area;
}

// |frame| carried onto the monitor |hwnd| is on, when it is on another one:
// at the same place relative to that monitor's work area, scaled by the two
// monitors' DPI, and fitted into it. A |frame| on no monitor any more - the
// one it was on unplugged - is only fitted into the new one, unscaled.
//
// For a maximized window: while it is maximized no message reports its
// restore frame, so when it is carried to another monitor - Win+Shift+Arrow,
// or its monitor unplugged - the frame last seen is still on the old one.
RECT OntoMonitorOf(HWND hwnd, const RECT& frame) {
  HMONITOR to = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
  HMONITOR from = MonitorFromRect(&frame, MONITOR_DEFAULTTONULL);
  if (from == to) {
    return frame;
  }
  const std::optional<RECT> to_area = FrameArea(to);
  if (!to_area) {
    return frame;
  }
  const std::optional<RECT> from_area = FrameArea(from);
  if (!from_area) {
    return FitInto(frame, *to_area);
  }
  const UINT from_dpi = FlutterDesktopGetDpiForMonitor(from);
  const UINT to_dpi = FlutterDesktopGetDpiForMonitor(to);
  const auto scale = [&](LONG length) -> LONG {
    return MulDiv(length, to_dpi, from_dpi);
  };
  const LONG left = to_area->left + scale(frame.left - from_area->left);
  const LONG top = to_area->top + scale(frame.top - from_area->top);
  return FitInto({left, top, left + scale(frame.right - frame.left),
                  top + scale(frame.bottom - frame.top)},
                 *to_area);
}

// Whether |hwnd| is maximized, or is minimized and comes back maximized.
bool IsOrRestoresMaximized(HWND hwnd) {
  if (IsZoomed(hwnd)) {
    return true;
  }
  if (!IsIconic(hwnd)) {
    return false;
  }
  WINDOWPLACEMENT placement{};
  placement.length = sizeof(placement);
  return GetWindowPlacement(hwnd, &placement) &&
         (placement.flags & WPF_RESTORETOMAXIMIZED) != 0;
}

// Keeps |placement| for the next run, and says whether the registry took it.
// Silent: a registry that will not take it costs the next run its place and
// nothing more, and there is nobody to tell.
bool Save(const WindowPlacement& placement) {
  const RECT& frame = placement.frame;
  const StoredPlacement stored{frame.left, frame.top, frame.right - frame.left,
                               frame.bottom - frame.top,
                               placement.maximized ? 1 : 0};
  return RegSetKeyValueW(HKEY_CURRENT_USER, kWindowPlacementKey, kValueName,
                         REG_BINARY, &stored,
                         sizeof(stored)) == ERROR_SUCCESS;
}

}  // namespace

std::optional<WindowPlacement> LoadWindowPlacement() {
  StoredPlacement stored{};
  DWORD size = sizeof(stored);
  // Anything but exactly one placement's bytes is not one.
  if (RegGetValueW(HKEY_CURRENT_USER, kWindowPlacementKey, kValueName,
                   RRF_RT_REG_BINARY, nullptr, &stored,
                   &size) != ERROR_SUCCESS ||
      size != sizeof(stored)) {
    return std::nullopt;
  }
  if (!IsCoordinate(stored.left) || !IsCoordinate(stored.top) ||
      !IsEdge(stored.width) || !IsEdge(stored.height)) {
    return std::nullopt;
  }
  const RECT frame{stored.left, stored.top, stored.left + stored.width,
                   stored.top + stored.height};

  // On the monitor the frame overlaps most, or nowhere when it overlaps none.
  const std::optional<RECT> area =
      FrameArea(MonitorFromRect(&frame, MONITOR_DEFAULTTONULL));
  if (!area) {
    return std::nullopt;
  }
  return WindowPlacement{FitInto(frame, *area), stored.maximized != 0};
}

WindowPlacementKeeper::WindowPlacementKeeper(HWND hwnd) {
  GetWindowRect(hwnd, &restored_frame_);
}

void WindowPlacementKeeper::OnMessage(HWND hwnd, UINT message) {
  switch (message) {
    // A drag reports every step of the way, and only where it stops matters.
    case WM_ENTERSIZEMOVE:
      dragging_ = true;
      return;
    case WM_EXITSIZEMOVE:
      dragging_ = false;
      break;
    case WM_WINDOWPOSCHANGED:
      // Neither the maximized frame nor the minimized one, parked off screen.
      // By this message IsZoomed and IsIconic describe the window as it now
      // is.
      if (!IsZoomed(hwnd) && !IsIconic(hwnd)) {
        GetWindowRect(hwnd, &restored_frame_);
      }
      if (dragging_) {
        return;
      }
      break;
    default:
      return;
  }
  const bool maximized = IsOrRestoresMaximized(hwnd);
  const WindowPlacement placement{
      maximized ? OntoMonitorOf(hwnd, restored_frame_) : restored_frame_,
      maximized};
  if (saved_ == placement) {
    return;
  }
  if (Save(placement)) {
    saved_ = placement;
  }
}
