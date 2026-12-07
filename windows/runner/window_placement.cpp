#include "window_placement.h"

#include <flutter_windows.h>

#include <algorithm>

namespace {

constexpr wchar_t kLeft[] = L"Left";
constexpr wchar_t kTop[] = L"Top";
constexpr wchar_t kWidth[] = L"Width";
constexpr wchar_t kHeight[] = L"Height";
constexpr wchar_t kMaximized[] = L"Maximized";

// Narrower or shorter than this is not a window anybody left: a value written
// by hand, or by something other than this file.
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

void WriteLong(HKEY key, const wchar_t* name, LONG value) {
  const DWORD stored = static_cast<DWORD>(value);
  RegSetValueExW(key, name, 0, REG_DWORD,
                 reinterpret_cast<const BYTE*>(&stored), sizeof(stored));
}

bool IsCoordinate(LONG value) {
  return value >= -kFarthest && value <= kFarthest;
}

bool IsEdge(LONG value) {
  return value >= kSmallestEdge && value <= kFarthest;
}

}  // namespace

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

  // The monitor the frame overlaps most, or none when it overlaps none.
  HMONITOR monitor = MonitorFromRect(&frame, MONITOR_DEFAULTTONULL);
  MONITORINFO info{};
  info.cbSize = sizeof(info);
  if (monitor == nullptr || !GetMonitorInfoW(monitor, &info)) {
    return std::nullopt;
  }

  // The monitor's work area, which leaves out the taskbar, widened by the
  // resize border Windows 10 and 11 keep invisible on a window's left, right
  // and bottom. A window's frame includes that border, so one left flush
  // against the edge of the work area has its frame that far outside it;
  // fitted to the bare work area it would come back that far in from the
  // edge, and that much smaller.
  const UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  const int padding = GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
  const int side = GetSystemMetricsForDpi(SM_CXSIZEFRAME, dpi) + padding;
  const int bottom = GetSystemMetricsForDpi(SM_CYSIZEFRAME, dpi) + padding;
  RECT area = info.rcWork;
  area.left -= side;
  area.right += side;
  area.bottom += bottom;

  return WindowPlacement{FitInto(frame, area), maximized.value_or(0) != 0};
}

void SaveWindowPlacement(const WindowPlacement& placement) {
  HKEY key = nullptr;
  if (RegCreateKeyExW(HKEY_CURRENT_USER, kWindowPlacementKey, 0, nullptr, 0,
                      KEY_SET_VALUE, nullptr, &key,
                      nullptr) != ERROR_SUCCESS) {
    return;
  }
  const RECT& frame = placement.frame;
  WriteLong(key, kLeft, frame.left);
  WriteLong(key, kTop, frame.top);
  WriteLong(key, kWidth, frame.right - frame.left);
  WriteLong(key, kHeight, frame.bottom - frame.top);
  WriteLong(key, kMaximized, placement.maximized ? 1 : 0);
  RegCloseKey(key);
}
