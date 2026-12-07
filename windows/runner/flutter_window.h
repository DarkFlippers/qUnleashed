#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>

#include <memory>
#include <optional>

#include "win32_window.h"
#include "window_placement.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

  // Whether the window comes up maximized when Flutter draws its first frame,
  // which is when it is first shown: for a window the last run left
  // maximized. Ignored for a window not resizable by then - the setup, update
  // and uninstall windows.
  // Call it before |Create|.
  void SetStartMaximized(bool maximized);

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // Follows the window's frame while it is neither maximized nor minimized,
  // and saves it with whether the window is maximized whenever either
  // changes - a drag once, where it stops (window_placement.h).
  void RememberPlacement(HWND hwnd, UINT const message);

  // The first time the window is shown, which is also when this run decides
  // whether it keeps the window's placement at all.
  void ShowFirst();

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  bool start_maximized_ = false;

  // Whether this run keeps the window's placement: decided by ShowFirst.
  bool remember_ = false;

  // Between the start and the end of a move or resize the user is dragging.
  bool dragging_ = false;

  // The window's frame the last time it was neither maximized nor minimized.
  RECT restored_frame_{};

  // What this run saved last, so that a message that changed nothing writes
  // nothing. Emptied when the registry refuses a write, so the next
  // WM_WINDOWPOSCHANGED outside a drag, or the next drag's end, writes the
  // placement as it is by then - even one equal to the last saved, which the
  // refused write may have left half overwritten.
  std::optional<WindowPlacement> saved_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
