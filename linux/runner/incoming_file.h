#ifndef RUNNER_INCOMING_FILE_H_
#define RUNNER_INCOMING_FILE_H_

#include <flutter_linux/flutter_linux.h>
#include <gio/gio.h>

// The files the app is asked to open, on their way to Dart: the Linux half of
// `IncomingFiles` in lib/services/incoming_file/service.dart. Main thread only.

// Puts `file` in line. It waits there until Dart asks, which on a start with a
// file is long after this.
void incoming_file_add(GFile* file);

void incoming_file_install(FlBinaryMessenger* messenger);

#endif  // RUNNER_INCOMING_FILE_H_
