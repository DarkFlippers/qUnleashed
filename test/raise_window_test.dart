// Which platforms the app brings its window forward on, and how. #870. That
// Linux's own way does it is not for a test here: it takes a desktop.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/connection/raise_window.dart';

import 'source_code.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  testWidgets('the window is raised on Windows and Linux alone', (
    tester,
  ) async {
    final calls = <String>[];
    for (final name in ['window_manager', 'qunleashed/window']) {
      final channel = MethodChannel(name);
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add('$name ${call.method}');
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }

    await raiseWindow?.call();

    expect(calls, switch (defaultTargetPlatform) {
      TargetPlatform.windows => ['window_manager focus'],
      TargetPlatform.linux => ['qunleashed/window raise'],
      _ => isEmpty,
    });
  }, variant: TargetPlatformVariant.all());

  // Nothing that runs here reaches these two: a test has no Linux runner, and
  // gives the notifier a way of its own to raise the window.
  test('the Linux runner answers on that channel', () {
    final raise = readSource('linux/runner/window_raise.cc');
    expect(raise, contains('"qunleashed/window"'));
    expect(raise, contains('"raise"'));
    expect(
      readSource('linux/runner/my_application.cc'),
      contains('window_raise_install('),
    );
  });

  test('the notifier of the app raises the window', () {
    expect(
      readSource('lib/services/connection/notification_service.dart'),
      contains('ConnectionNotificationService._(raise: raiseWindow)'),
    );
  });
}
