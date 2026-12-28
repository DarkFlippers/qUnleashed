import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Records what is put on the clipboard, or refuses it with [refuse].
///
/// [answer] runs before each write is taken, for a system that is slow or
/// that changes its mind; what it throws is the refusal.
List<String> mockClipboard(
  WidgetTester tester, {
  Object? refuse,
  FutureOr<void> Function()? answer,
}) {
  final copied = <String>[];
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method != 'Clipboard.setData') return null;
    if (refuse != null) throw refuse;
    await answer?.call();
    copied.add((call.arguments as Map)['text'] as String);
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return copied;
}
