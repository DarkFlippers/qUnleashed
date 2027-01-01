#include "incoming_files.h"

#include <flutter/standard_method_codec.h>

#include <memory>
#include <utility>

#include "utils.h"

IncomingFiles::IncomingFiles(flutter::BinaryMessenger* messenger,
                             std::function<void()> on_take)
    : channel_(messenger, "qunleashed/incoming_file",
               &flutter::StandardMethodCodec::GetInstance()) {
  channel_.SetMethodCallHandler(
      [this, on_take = std::move(on_take)](
          const flutter::MethodCall<flutter::EncodableValue>& call,
          std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
              result) {
        if (call.method_name() == "take") {
          on_take();
          result->Success(Next());
        } else {
          result->NotImplemented();
        }
      });
}

void IncomingFiles::Add(const std::vector<std::wstring>& files) {
  for (const std::wstring& file : files) {
    files_.push(file);
    channel_.InvokeMethod("arrived", nullptr);
  }
}

flutter::EncodableValue IncomingFiles::Next() {
  if (files_.empty()) return flutter::EncodableValue();
  // Empty for a name that is not valid UTF-16, which Windows allows and Dart
  // cannot open.
  const std::string path = Utf8FromUtf16(files_.front().c_str());
  files_.pop();
  return flutter::EncodableValue(flutter::EncodableMap{
      path.empty() ? std::make_pair(flutter::EncodableValue("cause"),
                                    flutter::EncodableValue("NotUtf16"))
                   : std::make_pair(flutter::EncodableValue("path"),
                                    flutter::EncodableValue(path))});
}
