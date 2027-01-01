#include "file_handover.h"

#include <stdlib.h>

#include <filesystem>
#include <system_error>
#include <utility>

namespace {

// A window property and not the class or the title: every Flutter app has the
// one, and the setup window has both.
constexpr wchar_t kAcceptsFiles[] = L"com.darkflippers.qunleashed.files";

// Tells our WM_COPYDATA from anyone else's.
constexpr ULONG_PTR kFilesMessage = 0x71554631;

// How long a start waits for another. Longer than an engine takes to start,
// which is when the other can neither answer nor give up its turn.
constexpr DWORD kPatienceMs = 10000;

BOOL CALLBACK FindAcceptingWindow(HWND window, LPARAM found) {
  if (GetPropW(window, kAcceptsFiles) == nullptr) return TRUE;
  *reinterpret_cast<HWND*>(found) = window;
  return FALSE;
}

}  // namespace

std::optional<std::vector<std::wstring>> FilesFromCommandLine() {
  std::vector<std::wstring> files;
  for (int i = 1; i < __argc; i++) {
    if (__wargv[i][0] == L'-') return std::nullopt;
    std::error_code error;
    std::wstring file = std::filesystem::absolute(__wargv[i], error).wstring();
    if (!error && !file.empty()) files.push_back(std::move(file));
  }
  return files;
}

bool OpensSetup() {
  // The longest path Windows has.
  std::wstring executable(32768, L'\0');
  executable.resize(GetModuleFileNameW(nullptr, executable.data(),
                                       static_cast<DWORD>(executable.size())));
  // `WindowsSetupController.setupFileName`.
  std::error_code error;
  return std::filesystem::exists(
      std::filesystem::path(executable).replace_filename(
          L"qunleashed_setup.exe"),
      error);
}

OpeningTurn::OpeningTurn()
    : mutex_(CreateMutexW(nullptr, FALSE,
                          L"Local\\com.darkflippers.qunleashed.opening")) {
  // Goes on without its turn after that: a second window is better than none.
  if (mutex_ != nullptr) WaitForSingleObject(mutex_, kPatienceMs);
}

OpeningTurn::~OpeningTurn() {
  if (mutex_ == nullptr) return;
  ReleaseMutex(mutex_);
  CloseHandle(mutex_);
}

bool HandOverFiles(const std::vector<std::wstring>& files) {
  // From the top down, so of two windows it is the one used last.
  HWND window = nullptr;
  EnumWindows(FindAcceptingWindow, reinterpret_cast<LPARAM>(&window));
  if (window == nullptr) return false;

  // Windows lets only the program the user has just started come to the front,
  // and that is this one.
  DWORD process = 0;
  GetWindowThreadProcessId(window, &process);
  AllowSetForegroundWindow(process);

  // Each path ends with a null, which none can contain.
  std::wstring paths;
  for (const std::wstring& file : files) {
    paths.append(file.c_str(), file.size() + 1);
  }
  COPYDATASTRUCT data = {};
  data.dwData = kFilesMessage;
  data.cbData = static_cast<DWORD>(paths.size() * sizeof(wchar_t));
  data.lpData = paths.data();
  DWORD_PTR taken = FALSE;
  return SendMessageTimeoutW(window, WM_COPYDATA, 0,
                             reinterpret_cast<LPARAM>(&data), SMTO_ABORTIFHUNG,
                             kPatienceMs, &taken) != 0 &&
         taken != 0;
}

void AcceptFiles(HWND window) {
  SetPropW(window, kAcceptsFiles, reinterpret_cast<HANDLE>(ULONG_PTR{1}));
}

void StopAcceptingFiles(HWND window) { RemovePropW(window, kAcceptsFiles); }

std::optional<std::vector<std::wstring>> FilesFromMessage(HWND window,
                                                          LPARAM lparam) {
  const auto* data = reinterpret_cast<const COPYDATASTRUCT*>(lparam);
  if (data == nullptr || data->dwData != kFilesMessage ||
      GetPropW(window, kAcceptsFiles) == nullptr) {
    return std::nullopt;
  }
  const std::wstring paths(static_cast<const wchar_t*>(data->lpData),
                           data->cbData / sizeof(wchar_t));
  std::vector<std::wstring> files;
  size_t start = 0;
  for (size_t end; (end = paths.find(L'\0', start)) != std::wstring::npos;
       start = end + 1) {
    files.push_back(paths.substr(start, end - start));
  }
  return files;
}
