#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>

#include <memory>

#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

  // Whether the window comes up maximized when Flutter draws its first frame,
  // which is when it is first shown: for a window the last run left
  // maximized. Call it before |Create|.
  void SetStartMaximized(bool maximized);

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // Follows the frame Restore would give the window back, and saves it with
  // whether the window is maximized at the moments worth keeping
  // (window_placement.h).
  void RememberPlacement(HWND hwnd, UINT const message, WPARAM const wparam);

  // The first time the window is shown.
  void ShowFirst();

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  bool start_maximized_ = false;

  // The window's frame the last time it was neither maximized nor minimized.
  RECT restored_frame_{};
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
