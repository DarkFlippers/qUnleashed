#ifndef RUNNER_INCOMING_FILES_H_
#define RUNNER_INCOMING_FILES_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include <functional>
#include <queue>
#include <string>
#include <vector>

// The files the app is asked to open, on their way to Dart: the Windows half of
// `IncomingFiles` in lib/services/incoming_file/service.dart. They wait here
// until Dart asks, which on a start with a file is long after this.
class IncomingFiles {
 public:
  // |on_take| runs each time Dart asks, which only the app does and the setup
  // window does not.
  IncomingFiles(flutter::BinaryMessenger* messenger,
                std::function<void()> on_take);

  void Add(const std::vector<std::wstring>& files);

 private:
  flutter::EncodableValue Next();

  std::queue<std::wstring> files_;
  flutter::MethodChannel<flutter::EncodableValue> channel_;
};

#endif  // RUNNER_INCOMING_FILES_H_
