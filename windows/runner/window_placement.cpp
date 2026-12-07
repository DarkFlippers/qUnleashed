#include "window_placement.h"

#include <flutter_windows.h>

#include <algorithm>

namespace {

constexpr wchar_t kLeft[] = L"Left";
constexpr wchar_t kTop[] = L"Top";
constexpr wchar_t kWidth[] = L"Width";
constexpr wchar_t kHeight[] = L"Height";
constexpr wchar_t kMaximized[] = L"Maximized";

// Narrower or shorter than this is a value written by hand, or a window
// dragged down to little more than its title bar: neither is worth putting
// back, and the window opens at the default instead.
constexpr LONG kSmallestEdge = 100;

// Past this a coordinate is on no desktop Windows can put together, and adding
// a width to it could overflow.
constexpr LONG kFarthest = 1 << 16;

std::optional<LONG> ReadLong(HKEY key, const wchar_t* name) {
  DWORD value = 0;
  DWORD size = sizeof(value);
  if (RegGetValueW(key, nullptr, name, RRF_RT_REG_DWORD, nullptr, &value,
                   &size) != ERROR_SUCCESS) {
    return std::nullopt;
  }
  // Kept as a DWORD and read back signed: a monitor to the left of or above
  // the main one has negative coordinates.
  return static_cast<LONG>(value);
}

bool WriteLong(HKEY key, const wchar_t* name, LONG value) {
  const DWORD stored = static_cast<DWORD>(value);
  return RegSetValueExW(key, name, 0, REG_DWORD,
                        reinterpret_cast<const BYTE*>(&stored),
                        sizeof(stored)) == ERROR_SUCCESS;
}

bool IsCoordinate(LONG value) {
  return value >= -kFarthest && value <= kFarthest;
}

bool IsEdge(LONG value) {
  return value >= kSmallestEdge && value <= kFarthest;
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

}  // namespace

bool operator==(const WindowPlacement& a, const WindowPlacement& b) {
  return EqualRect(&a.frame, &b.frame) && a.maximized == b.maximized;
}

RECT FitInto(const RECT& frame, const RECT& area) {
  const LONG width =
      std::min(frame.right - frame.left, area.right - area.left);
  const LONG height =
      std::min(frame.bottom - frame.top, area.bottom - area.top);
  const LONG left = std::clamp(frame.left, area.left, area.right - width);
  const LONG top = std::clamp(frame.top, area.top, area.bottom - height);
  return RECT{left, top, left + width, top + height};
}

std::optional<WindowPlacement> LoadWindowPlacement() {
  HKEY key = nullptr;
  if (RegOpenKeyExW(HKEY_CURRENT_USER, kWindowPlacementKey, 0,
                    KEY_QUERY_VALUE, &key) != ERROR_SUCCESS) {
    return std::nullopt;
  }
  const std::optional<LONG> left = ReadLong(key, kLeft);
  const std::optional<LONG> top = ReadLong(key, kTop);
  const std::optional<LONG> width = ReadLong(key, kWidth);
  const std::optional<LONG> height = ReadLong(key, kHeight);
  const std::optional<LONG> maximized = ReadLong(key, kMaximized);
  RegCloseKey(key);

  if (!left || !top || !width || !height || !IsCoordinate(*left) ||
      !IsCoordinate(*top) || !IsEdge(*width) || !IsEdge(*height)) {
    return std::nullopt;
  }
  const RECT frame{*left, *top, *left + *width, *top + *height};

  // On the monitor the frame overlaps most, or nowhere when it overlaps none.
  const std::optional<RECT> area =
      FrameArea(MonitorFromRect(&frame, MONITOR_DEFAULTTONULL));
  if (!area) {
    return std::nullopt;
  }
  return WindowPlacement{FitInto(frame, *area), maximized.value_or(0) != 0};
}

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
  // Off every monitor: the one it was on is gone.
  if (!from_area) {
    return FitInto(frame, *to_area);
  }
  const UINT from_dpi = FlutterDesktopGetDpiForMonitor(from);
  const UINT to_dpi = FlutterDesktopGetDpiForMonitor(to);
  const auto scale = [&](LONG length) -> LONG {
    return from_dpi == 0 ? length : MulDiv(length, to_dpi, from_dpi);
  };
  const LONG left = to_area->left + scale(frame.left - from_area->left);
  const LONG top = to_area->top + scale(frame.top - from_area->top);
  return FitInto({left, top, left + scale(frame.right - frame.left),
                  top + scale(frame.bottom - frame.top)},
                 *to_area);
}

bool SaveWindowPlacement(const WindowPlacement& placement) {
  HKEY key = nullptr;
  if (RegCreateKeyExW(HKEY_CURRENT_USER, kWindowPlacementKey, 0, nullptr, 0,
                      KEY_SET_VALUE, nullptr, &key,
                      nullptr) != ERROR_SUCCESS) {
    return false;
  }
  const RECT& frame = placement.frame;
  // `&=` and not `&&`: each value is written even after an earlier one
  // fails, so the registry keeps as much of the placement as it takes.
  bool saved = WriteLong(key, kLeft, frame.left);
  saved &= WriteLong(key, kTop, frame.top);
  saved &= WriteLong(key, kWidth, frame.right - frame.left);
  saved &= WriteLong(key, kHeight, frame.bottom - frame.top);
  saved &= WriteLong(key, kMaximized, placement.maximized ? 1 : 0);
  RegCloseKey(key);
  return saved;
}
