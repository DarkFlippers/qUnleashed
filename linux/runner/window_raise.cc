#include "window_raise.h"

#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif
#ifdef GDK_WINDOWING_WAYLAND
#include <gdk/gdkwayland.h>
#endif

#include <cstring>

// The token of the last click on a notification, until a raise takes it.
//
// A desktop does not let a window in the background come forward by itself: it
// only marks it as asking for attention. What lets it is this token, which the
// notification server sends just before it reports the click. The notification
// plugin does not pass it on. GNOME sends one only to an app whose .desktop
// file is installed.
//
// It may belong to another app's notification, because the signal can be a
// broadcast. So it is only kept here, and used when Dart reports a click on one
// of ours, if it came just before that.
static gchar* click_token = nullptr;
static gint64 click_token_time = 0;
static const gint64 kClickTokenLife = 5 * G_USEC_PER_SEC;

static void activation_token_cb(GDBusConnection* connection,
                                const gchar* sender, const gchar* path,
                                const gchar* interface, const gchar* signal,
                                GVariant* parameters, gpointer user_data) {
  if (!g_variant_is_of_type(parameters, G_VARIANT_TYPE("(us)"))) return;
  g_free(click_token);
  g_variant_get(parameters, "(us)", nullptr, &click_token);
  click_token_time = g_get_monotonic_time();
}

static void session_bus_cb(GObject* source, GAsyncResult* result,
                           gpointer user_data) {
  g_autoptr(GError) error = nullptr;
  // Not unreferenced: it is the process's shared one, and the subscription
  // lasts as long as the process does.
  GDBusConnection* bus = g_bus_get_finish(result, &error);
  if (bus == nullptr) {
    g_warning("No session bus for notification clicks: %s", error->message);
    return;
  }
  // From any sender. GNOME answers each app on the connection it posted from,
  // which is the plugin's own, and what reaches this one is the broadcast that
  // the shell makes under another name.
  g_dbus_connection_signal_subscribe(
      bus, nullptr, "org.freedesktop.Notifications", "ActivationToken",
      "/org/freedesktop/Notifications", nullptr, G_DBUS_SIGNAL_FLAGS_NONE,
      activation_token_cb, nullptr, nullptr);
}

static void raise_window(GtkWindow* window) {
  g_autofree gchar* token = g_steal_pointer(&click_token);
  const gboolean fresh =
      g_get_monotonic_time() - click_token_time < kClickTokenLife;
  if (token != nullptr && *token != '\0' && fresh) {
    GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(window));
#ifdef GDK_WINDOWING_WAYLAND
    if (GDK_IS_WAYLAND_DISPLAY(display)) {
      gdk_wayland_display_set_startup_notification_id(display, token);
    }
#endif
#ifdef GDK_WINDOWING_X11
    // Takes the time of the click from the token, which is what a window
    // manager compares here.
    if (GDK_IS_X11_DISPLAY(display)) gtk_window_set_startup_id(window, token);
#endif
  }
  gtk_window_present(window);
}

static void method_call_cb(FlMethodChannel* channel, FlMethodCall* call,
                           gpointer user_data) {
  g_autoptr(FlMethodResponse) response = nullptr;
  if (strcmp(fl_method_call_get_name(call), "raise") == 0) {
    raise_window(GTK_WINDOW(user_data));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

void window_raise_install(GtkWindow* window, FlBinaryMessenger* messenger) {
  g_bus_get(G_BUS_TYPE_SESSION, nullptr, session_bus_cb, nullptr);

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  FlMethodChannel* channel = fl_method_channel_new(
      messenger, "qunleashed/window", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, method_call_cb, window,
                                            nullptr);
  g_object_set_data_full(G_OBJECT(window), "window-raise-channel", channel,
                         g_object_unref);
}
