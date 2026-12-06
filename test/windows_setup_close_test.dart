import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/windows_setup/setup_window.dart';
import 'package:qunleashed/services/windows_setup/controller.dart';
import 'package:window_manager/window_manager.dart';

/// The setup and uninstall windows' close button, and how they end: through
/// the real `window_manager` channel, the way `app_shutdown_test.dart` drives
/// the app's own.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('window_manager');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late List<String> platform;
  late bool answerDestroy;
  late Object? preventCloseError;
  late int quits;

  setUp(() {
    platform = [];
    answerDestroy = true;
    preventCloseError = null;
    quits = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      platform.add(
        call.method == 'setPreventClose'
            ? 'setPreventClose:${(call.arguments as Map)['isPreventClose']}'
            : call.method,
      );
      final error = preventCloseError;
      if (call.method == 'setPreventClose' && error != null) throw error;
      if (call.method == 'destroy' && !answerDestroy) {
        return Completer<Object?>().future;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  });

  /// The X, delivered the way the platform delivers it.
  Future<void> clickTheX() async {
    await messenger.handlePlatformMessage(
      'window_manager',
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('onEvent', {'eventName': 'close'}),
      ),
      (_) {},
    );
    await pumpEventQueue();
  }

  WindowsSetupController controller() => WindowsSetupController(
    executablePath: r'C:\Temp\qunleashed-self-1\qunleashed.exe',
    installed: null,
    onJustRun: () async {},
    quit: () async => quits++,
  );

  /// windowManager keeps a process-wide list of listeners, so one left
  /// behind here would answer the X in later cases.
  CloseThrough closeThrough(Future<void> Function() close) {
    final button = CloseThrough('[Setup]', close);
    addTearDown(() => windowManager.removeListener(button));
    return button;
  }

  group('CloseThrough', () {
    test('the X goes through Cancel, and closes once', () async {
      final c = controller();
      final button = closeThrough(c.cancel);
      await button.install();
      expect(platform, ['setPreventClose:true']);

      await clickTheX();
      await clickTheX();
      expect(quits, 1);
    });

    test('a prevent-close that fails leaves the X working', () async {
      // The listener goes on first: prevent-close with nothing to answer the
      // close would be a window that cannot be closed.
      preventCloseError = PlatformException(code: 'nope');
      final c = controller();
      final button = closeThrough(c.cancel);
      await expectLater(button.install(), throwsA(isA<PlatformException>()));

      await clickTheX();
      expect(quits, 1);
    });

    test('released for the app, the X no longer reaches the setup', () async {
      final c = controller();
      final button = closeThrough(c.cancel);
      await button.install();
      await button.release();
      expect(platform, ['setPreventClose:true', 'setPreventClose:false']);

      await clickTheX();
      expect(quits, 0);
    });
  });

  group('closeSetupWindow', () {
    // In the one list the channel writes to, so the order shows.
    Future<void> close() => closeSetupWindow(
      '[Setup]',
      () async => platform.add('flush'),
      exitProcess: (code) => platform.add('exit:$code'),
    );

    test('sends the reports, then the window, then the process', () async {
      await close();
      expect(platform, ['flush', 'destroy', 'exit:0']);
    });

    testWidgets('ends the process when the window does not go', (tester) async {
      // With prevent-close on, a destroy that never answers would otherwise
      // be a window only Task Manager could close: every button is spent.
      answerDestroy = false;
      unawaited(close());
      await tester.pump(const Duration(seconds: 3));
      expect(platform, ['flush', 'destroy', 'exit:0']);
    });
  });
}
