#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif
#ifdef GDK_WINDOWING_WAYLAND
#include <gdk/gdkwayland.h>
#endif

#include "flutter/generated_plugin_registrant.h"
#include "incoming_file.h"
#include "window_raise.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Whether to draw GTK's header bar. On X11 only GNOME Shell gets one, as its
// native look; any other window manager gets a plain title. On Wayland the
// compositor says, through KDE's server-decoration protocol, whether it
// prefers to draw title bars itself, and with a plain title GTK lets it: KWin
// then draws its own rather than GTK's look (#502). A compositor that does
// not - GNOME's among them - keeps the header bar.
static gboolean use_header_bar(GtkWindow* window) {
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_window_get_screen(window);
  if (GDK_IS_X11_SCREEN(screen)) {
    return g_strcmp0(gdk_x11_screen_get_window_manager_name(screen),
                     "GNOME Shell") == 0;
  }
#endif
#ifdef GDK_WINDOWING_WAYLAND
  GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(window));
  if (GDK_IS_WAYLAND_DISPLAY(display)) {
    return !gdk_wayland_display_prefers_ssd(display);
  }
#endif
  return TRUE;
}

// The window was asked to close, and nothing takes that back: Dart closes the
// link first, for up to several seconds (lib/app/shutdown.dart). A start in
// that time has to open a window of its own, so this process gives up the name
// that would bring it here.
static gboolean window_closing_cb(GtkWidget* window, GdkEvent* event,
                                  GApplication* application) {
  GDBusConnection* bus = g_application_get_dbus_connection(application);
  if (bus != nullptr) {
    g_dbus_connection_call(
        bus, "org.freedesktop.DBus", "/org/freedesktop/DBus",
        "org.freedesktop.DBus", "ReleaseName",
        g_variant_new("(s)", g_application_get_application_id(application)),
        nullptr, G_DBUS_CALL_FLAGS_NONE, -1, nullptr, nullptr, nullptr);
  }
  return FALSE;
}

// Implements GApplication::activate. Runs again in this process when the app
// is started while it is open.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  GList* windows = gtk_application_get_windows(GTK_APPLICATION(application));
  if (windows != nullptr) {
    // One with no frame yet is not shown, and will come up by itself.
    if (gtk_widget_get_visible(GTK_WIDGET(windows->data))) {
      gtk_window_present(GTK_WINDOW(windows->data));
    }
    return;
  }

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));

  if (use_header_bar(window)) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    gtk_widget_show(GTK_WIDGET(header_bar));
    gtk_header_bar_set_title(header_bar, "qUnleashed");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "qUnleashed");
  }

  gtk_window_set_default_size(window, 1280, 720);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  // Before the plugins: window_manager holds the close back, and a handler
  // after its own would not run.
  g_signal_connect(window, "delete-event", G_CALLBACK(window_closing_cb),
                   application);

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));
  FlBinaryMessenger* messenger =
      fl_engine_get_binary_messenger(fl_view_get_engine(view));
  window_raise_install(window, messenger);
  incoming_file_install(messenger);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::open. As `activate`, also for another start's files.
static void my_application_open(GApplication* application, GFile** files,
                                gint n_files, const gchar* hint) {
  for (gint i = 0; i < n_files; i++) incoming_file_add(files[i]);
  g_application_activate(application);
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  // A switch is Dart's to read; the rest are files. Made absolute here, because
  // the process that opens them can have another working directory.
  g_autoptr(GPtrArray) files = g_ptr_array_new_with_free_func(g_object_unref);
  for (gchar** argument = self->dart_entrypoint_arguments;
       *argument != nullptr; argument++) {
    if (**argument != '-' && **argument != '\0') {
      g_ptr_array_add(files, g_file_new_for_commandline_arg(*argument));
    }
  }

  // Either goes to the app that is open already, when there is one, and then
  // this process ends.
  if (files->len > 0) {
    g_application_open(application, reinterpret_cast<GFile**>(files->pdata),
                       files->len, "");
  } else {
    g_application_activate(application);
  }
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->open = my_application_open;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  int flags = G_APPLICATION_HANDLES_OPEN;
#ifndef NDEBUG
  // `flutter run` beside an installed copy is to start the build, and not to
  // bring that copy to the front.
  flags |= G_APPLICATION_NON_UNIQUE;
#endif
  return MY_APPLICATION(
      g_object_new(my_application_get_type(), "application-id", APPLICATION_ID,
                   "flags", static_cast<GApplicationFlags>(flags), nullptr));
}
