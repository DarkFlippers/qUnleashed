/// What the app asked the system to open.
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Answers the launcher channel until the test ends, and returns the list the
/// addresses arrive in.
///
/// `open_url_test.dart` has a handler of its own, because what it is about is
/// a launcher that fails.
List<String?> recordOpenedUrls() {
  final opened = <String?>[];
  const channel = MethodChannel('plugins.flutter.io/url_launcher');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    opened.add((call.arguments as Map)['url'] as String?);
    return true;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  return opened;
}
