// The Android side of `IncomingFiles`, for a test: what another app has opened
// or shared, waiting for the app to take it.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/incoming_file/service.dart';

class FakePhone {
  FakePhone() {
    _messenger.setMockMethodCallHandler(_channel, (call) async {
      if (call.method != 'take') throw MissingPluginException(call.method);
      return waiting.isEmpty ? null : waiting.removeAt(0);
    });
    addTearDown(() => _messenger.setMockMethodCallHandler(_channel, null));
  }

  static const _channel = MethodChannel(IncomingFiles.channelName);
  static const _codec = StandardMethodCodec();

  TestDefaultBinaryMessenger get _messenger =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  /// Oldest first, each as `IncomingFileChannel.kt` describes it.
  final List<Map<String, Object?>> waiting = [];

  /// Puts [file] in line and tells the app, as when it arrives while the app
  /// is running.
  Future<void> send(Map<String, Object?> file) {
    waiting.add(file);
    return call('arrived');
  }

  /// Calls [method] on the Dart side and waits for its answer.
  Future<void> call(String method) async {
    final answer = await _messenger.handlePlatformMessage(
      _channel.name,
      _codec.encodeMethodCall(MethodCall(method)),
      null,
    );
    if (answer == null) throw MissingPluginException(method);
    _codec.decodeEnvelope(answer);
  }
}
