#include "flutter_window.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"

namespace {

// Whether the user can resize |hwnd|. `fitWindowToSetup` in
// lib/pages/windows_setup/setup_window.dart takes that away from the setup,
// update and uninstall windows before their first frame: `setResizable(false)`
// clears WS_THICKFRAME.
bool HasResizableFrame(HWND hwnd) {
  return (GetWindowLongPtr(hwnd, GWL_STYLE) & WS_THICKFRAME) != 0;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project,
                             bool start_maximized)
    : project_(project), start_maximized_(start_maximized) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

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
  // kept it would put the installed app there too - every copy shares the one
  // key. A start of the download that offers Just run always shows the setup
  // window first, so the app it starts that way opens at that default size
  // every time and keeps nothing. Before the window is shown, so the keeper
  // sees it shown.
  if (HasResizableFrame(GetHandle())) {
    placement_.emplace(GetHandle());
  }
  if (start_maximized_ && placement_) {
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
  if (placement_) {
    placement_->OnMessage(hwnd, message);
  }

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
