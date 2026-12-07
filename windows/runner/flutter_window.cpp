#include "flutter_window.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "window_placement.h"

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

  // The frame |Create| gave the window, which no move reports.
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
  // Not the setup window, which a maximize would stretch over the screen: Dart
  // has fixed it at its own size by now.
  if (start_maximized_ && HasResizableFrame(GetHandle())) {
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
  // Before Flutter and its plugins see the message: while the app holds the
  // close back for its own shutdown, window_manager answers WM_CLOSE itself
  // and it goes no further.
  RememberPlacement(hwnd, message, wparam);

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

void FlutterWindow::RememberPlacement(HWND hwnd,
                                      UINT const message,
                                      WPARAM const wparam) {
  switch (message) {
    case WM_WINDOWPOSCHANGED:
      // Neither the maximized frame nor the minimized one, parked off screen.
      // Windows sets the style before it moves the window for either, which
      // is how WM_SIZE, sent from this message, tells SIZE_MAXIMIZED apart.
      if (!IsZoomed(hwnd) && !IsIconic(hwnd)) {
        GetWindowRect(hwnd, &restored_frame_);
      }
      return;
    // Closing: the X, Alt+F4, the taskbar, and the app's own update quitting
    // through `windowManager.close`. Here and not at WM_DESTROY, because
    // Dart's shutdown ends the process itself (`exitAfterReports` in
    // lib/app/shutdown.dart), racing the runner's own teardown.
    case WM_CLOSE:
    // The end of a move or resize by hand, so that a run that never closes -
    // killed, or crashed - still leaves its last place behind.
    case WM_EXITSIZEMOVE:
      break;
    // Signing out or shutting down, which closes no window. FALSE when the
    // session goes on after all.
    case WM_ENDSESSION:
      if (!wparam) {
        return;
      }
      break;
    default:
      return;
  }
  if (!HasResizableFrame(hwnd)) {
    return;
  }
  SaveWindowPlacement({restored_frame_, IsOrRestoresMaximized(hwnd)});
}
