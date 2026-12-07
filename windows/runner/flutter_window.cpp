#include "flutter_window.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"

namespace {

// Whether the user can resize |hwnd|. Dart takes that away from the setup,
// update and uninstall windows - small, fixed, and not the app - before their
// first frame (`fitWindowToSetup` in lib/pages/windows_setup/setup_window.dart
// calls `setResizable(false)`, which clears WS_THICKFRAME), and gives it back
// when "Just run" hands the window to the app.
bool HasResizableFrame(HWND hwnd) {
  return (GetWindowLongPtr(hwnd, GWL_STYLE) & WS_THICKFRAME) != 0;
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

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

void FlutterWindow::SetStartMaximized(bool maximized) {
  start_maximized_ = maximized;
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  // The frame |Create| gave the window. A window first shown maximized reports
  // only its maximized frame until it is restored, and this is the frame
  // Restore gives back.
  GetWindowRect(GetHandle(), &restored_frame_);

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->ShowFirst();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::ShowFirst() {
  // Not the setup, update or uninstall window, which Dart has fixed at its own
  // size by now, and which a maximize would stretch over the screen. Decided
  // here, once, for the whole run: after "Just run" the window is the app's,
  // resizable again but at the default size in the middle of the screen, and
  // saved it would put the installed app there too - every copy shares the
  // one key.
  remember_ = HasResizableFrame(GetHandle());
  if (start_maximized_ && remember_) {
    ShowWindow(GetHandle(), SW_SHOWMAXIMIZED);
  } else {
    Show();
  }
}

void FlutterWindow::OnDestroy() {
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Before Flutter and its plugins see the message: window_manager answers
  // WM_EXITSIZEMOVE itself, and it goes no further.
  RememberPlacement(hwnd, message);

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}

// Saved as it changes rather than at the close, so that a run that never
// closes its window - killed, crashed, or ended by a sign-out, which can end
// the process once WM_ENDSESSION returns - still leaves its last place
// behind.
void FlutterWindow::RememberPlacement(HWND hwnd, UINT const message) {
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
  if (!remember_) {
    return;
  }
  const bool maximized = IsOrRestoresMaximized(hwnd);
  const WindowPlacement placement{
      maximized ? OntoMonitorOf(hwnd, restored_frame_) : restored_frame_,
      maximized};
  if (saved_ == placement) {
    return;
  }
  if (SaveWindowPlacement(placement)) {
    saved_ = placement;
  } else {
    saved_.reset();
  }
}
