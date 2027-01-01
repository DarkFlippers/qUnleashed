#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <optional>

#include "file_handover.h"
#include "flutter_window.h"
#include "utils.h"
#include "window_placement.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // A start with files gives them to the window that is open already. One
  // without opens a window of its own all the same, and takes its turn so that
  // a file opened right after it finds that window.
  const std::optional<std::vector<std::wstring>> files =
      FilesFromCommandLine();
  std::optional<OpeningTurn> turn;
  if (files) {
    turn.emplace();
    if (!files->empty() && HandOverFiles(*files)) {
      return EXIT_SUCCESS;
    }
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  // Where the last run left the window, while that is still on a screen.
  // Otherwise the default, whose size `appWindowSize` in
  // lib/pages/windows_setup/setup_window.dart repeats.
  const std::optional<WindowPlacement> saved = LoadWindowPlacement();
  FlutterWindow window(project, saved && saved->maximized,
                       files.value_or(std::vector<std::wstring>()),
                       files && !OpensSetup());
  const bool created =
      saved ? window.Create(L"qUnleashed", saved->frame)
            : window.Create(L"qUnleashed", Win32Window::Point(10, 10),
                            Win32Window::Size(1280, 720));
  if (!created) {
    return EXIT_FAILURE;
  }
  turn.reset();
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
