#include "incoming_file.h"

static GQueue files = G_QUEUE_INIT;

// Kept for the life of the process, as the engine is.
static FlMethodChannel* channel = nullptr;

static FlValue* next_file() {
  g_autoptr(GFile) file = G_FILE(g_queue_pop_head(&files));
  if (file == nullptr) return fl_value_new_null();

  FlValue* answer = fl_value_new_map();
  g_autofree gchar* path = g_file_get_path(file);
  // Dart strings are UTF-8 and a Linux file name need not be.
  if (path != nullptr && g_utf8_validate(path, -1, nullptr)) {
    fl_value_set_string_take(answer, "path", fl_value_new_string(path));
  } else {
    fl_value_set_string_take(answer, "error",
                             fl_value_new_string("unreadable"));
    fl_value_set_string_take(
        answer, "cause",
        fl_value_new_string(path == nullptr ? "NoLocalPath" : "NotUtf8"));
  }
  return answer;
}

static void method_call_cb(FlMethodChannel* channel, FlMethodCall* call,
                           gpointer user_data) {
  g_autoptr(FlMethodResponse) response = nullptr;
  if (g_strcmp0(fl_method_call_get_name(call), "take") == 0) {
    g_autoptr(FlValue) answer = next_file();
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(answer));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

void incoming_file_add(GFile* file) {
  g_queue_push_tail(&files, g_object_ref(file));
  if (channel != nullptr) {
    fl_method_channel_invoke_method(channel, "arrived", nullptr, nullptr,
                                    nullptr, nullptr);
  }
}

void incoming_file_install(FlBinaryMessenger* messenger) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  channel = fl_method_channel_new(messenger, "qunleashed/incoming_file",
                                  FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, method_call_cb, nullptr,
                                            nullptr);
}
