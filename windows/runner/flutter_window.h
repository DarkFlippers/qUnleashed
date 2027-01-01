#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>

#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "incoming_files.h"
#include "win32_window.h"
#include "window_placement.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|,
  // which comes up maximized when it is first shown if |start_maximized| -
  // for a window the last run left maximized - and ShowFirst keeps it. |files|
  // are what the app was started with, for Dart to open. |is_app| is false when
  // this may be another window, and it then takes files once Dart asks for one.
  FlutterWindow(const flutter::DartProject& project, bool start_maximized,
                std::vector<std::wstring> files, bool is_app);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The first time the window is shown, when Flutter draws its first frame,
  // which is also when this run decides whether it keeps the window's
  // placement at all.
  void ShowFirst();

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  const bool start_maximized_;

  const std::vector<std::wstring> start_files_;
  const bool is_app_;
  bool closing_ = false;

  // Uses the controller's messenger, so OnDestroy ends it first.
  std::optional<IncomingFiles> incoming_files_;

  // Keeps the window's placement, in a run ShowFirst decides keeps it.
  std::optional<WindowPlacementKeeper> placement_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
