#ifndef RUNNER_WINDOW_RAISE_H_
#define RUNNER_WINDOW_RAISE_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

// Lets Dart bring @window forward after a click on one of the app's
// notifications, over the channel that lib/services/connection/raise_window.dart
// calls. #870.
void window_raise_install(GtkWindow* window, FlBinaryMessenger* messenger);

#endif  // RUNNER_WINDOW_RAISE_H_
