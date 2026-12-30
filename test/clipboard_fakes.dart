import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Records what is put on the clipboard, which holds [text] for a paste.
/// [refuse] is what both end in when it is set.
///
/// [answer] runs before each write is taken, for a system that is slow or
/// that changes its mind; what it throws is the refusal.
List<String> mockClipboard(
  WidgetTester tester, {
  String? text,
  Object? refuse,
  FutureOr<void> Function()? answer,
}) {
  final copied = <String>[];
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (!call.method.startsWith('Clipboard.')) return null;
    // What a text field asks for its menu.
    if (call.method == 'Clipboard.hasStrings') return {'value': text != null};
    if (refuse != null) throw refuse;
    if (call.method != 'Clipboard.setData') {
      return text == null ? null : {'text': text};
    }
    await answer?.call();
    copied.add((call.arguments as Map)['text'] as String);
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return copied;
}
