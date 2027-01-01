#ifndef RUNNER_FILE_HANDOVER_H_
#define RUNNER_FILE_HANDOVER_H_

#include <windows.h>

#include <optional>
#include <string>
#include <vector>

// Files the app is started with go to the window that is open already, when
// there is one. Explorer starts the app once for each file the user opens.

// The files on this process's command line, as absolute paths. Null when there
// is a switch on it: that start is for the update or uninstall window, or for
// a notification the user clicked.
std::optional<std::vector<std::wstring>> FilesFromCommandLine();

// Whether this is the unpacked download, which opens the setup window first.
bool OpensSetup();

// Lets one start at a time look for an open window and, when there is none,
// make its own. Otherwise several files opened at once would each get one.
class OpeningTurn {
 public:
  OpeningTurn();
  ~OpeningTurn();
  OpeningTurn(const OpeningTurn&) = delete;
  OpeningTurn& operator=(const OpeningTurn&) = delete;

 private:
  HANDLE mutex_;
};

// Passes |files| to the open window, which comes to the front. False when there
// is none, or it cannot be reached, as one that runs as administrator.
bool HandOverFiles(const std::vector<std::wstring>& files);

// Marks |window| as one that takes files, for HandOverFiles to find.
void AcceptFiles(HWND window);
void StopAcceptingFiles(HWND window);

// What another start handed over, when that is what this WM_COPYDATA to
// |window| carries and it takes files.
std::optional<std::vector<std::wstring>> FilesFromMessage(HWND window,
                                                          LPARAM lparam);

#endif  // RUNNER_FILE_HANDOVER_H_
