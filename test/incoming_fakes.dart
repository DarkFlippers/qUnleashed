// The platform's side of `IncomingFiles`, for a test: what another app has opened
// or shared, waiting for the app to take it, and the documents a pick can name.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/incoming_file/service.dart';

import 'documents_root_fakes.dart';

class FakePhone {
  FakePhone() {
    _messenger.setMockMethodCallHandler(
      _channel,
      (call) async => switch (call.method) {
        'take' => waiting.isEmpty ? null : waiting.removeAt(0),
        'copyPicked' => _copy(call.arguments as Map<Object?, Object?>),
        final other => throw MissingPluginException(other),
      },
    );
    addTearDown(() => _messenger.setMockMethodCallHandler(_channel, null));
  }

  static const _channel = MethodChannel(IncomingFiles.channelName);
  static const _codec = StandardMethodCodec();

  TestDefaultBinaryMessenger get _messenger =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  /// Oldest first, each as `IncomingFileChannel.kt` describes it.
  final List<Map<String, Object?>> waiting = [];

  /// Where picked documents are copied to.
  late final Directory copies = useTempRoot();

  /// What can be read, by its address. A picked document that is not here
  /// cannot be.
  final Map<String, String> documents = {};

  /// Holds every copy until it is done: a cloud drive that takes its time.
  Future<void>? download;

  /// Each copy is alone in a folder, as `IncomingFileChannel.kt` makes them.
  Future<String> _copy(Map<Object?, Object?> asked) async {
    await download;
    final contents = documents[asked['uri']];
    if (contents == null) {
      throw PlatformException(code: 'FileNotFoundException');
    }
    final name = asked['name']! as String;
    final folder = copies.createTempSync();
    final copy = File('${folder.path}${Platform.pathSeparator}$name')
      ..writeAsStringSync(contents);
    return copy.path;
  }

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
