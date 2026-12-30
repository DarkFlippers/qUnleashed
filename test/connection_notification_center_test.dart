// Who brings the notification plugin up for "Connection Lost". Where push
// runs, push does. Where it does not, on Windows and Linux, nothing did, and
// the notification never showed there. #865.
//
// A file of its own: `NotificationCenter` is a singleton for the life of the
// process, and every case in `background_link_test.dart` brings it up first.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/connection/link_service.dart';
import 'package:qunleashed/services/connection/notification_service.dart';
import 'package:qunleashed/services/notifications/notification_center.dart';
import 'package:qunleashed/services/notifications/push_service.dart';
import 'package:qunleashed/services/permissions/center.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'background_link_test.dart' show LinkStates;
import 'link_autoconnect_test.dart' show FakeDialClient;
import 'link_fixture.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const notifications = MethodChannel(
    'dexterous.com/flutter/local_notifications',
  );
  const window = MethodChannel('window_manager');
  final flipper = ble('b1');

  // One case, because its halves have to run in this order: the first needs
  // a center that nothing has brought up, and nothing can take it down again.
  //
  // The second half is the app's own service on a computer, and the test runs
  // on Windows or Linux, where push does not run. On a Mac it does, and push
  // brings the center up there.
  testWidgets(
    'is posted where push does not run, by a plugin the notifier brought up',
    (tester) async {
      SharedPreferences.setMockInitialValues(const {});
      await rewindDeviceSettings(usbAuto: false, bleAuto: true);
      final client = FakeDialClient()..waitsInRange = 0;
      addTearDown(client.close);
      final links = LinkService.forTest(client);

      final calls = <String>[];
      messenger.setMockMethodCallHandler(notifications, (call) async {
        calls.add(call.method);
        return call.method == 'initialize' ? true : null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(notifications, null),
      );
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      // Another app's window is in front, so the notification is wanted.
      messenger.setMockMethodCallHandler(
        window,
        (call) async => call.method == 'isFocused' ? false : null,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(window, null));

      Future<void> lose(ConnectionNotificationService service) async {
        await service.start(
          client,
          permissions: PermissionCenter(),
          links: links,
        );
        service.didChangeAppLifecycleState(AppLifecycleState.paused);
        client.up(flipper);
        await tester.pump(const Duration(seconds: 1));
        client.gone();
        await tester.pump(const Duration(seconds: 3));
        service.stop();
      }

      // Where push runs, the notifier leaves the plugin to it.
      await lose(ConnectionNotificationService.forTest());
      expect(NotificationCenter.instance.isReady, isFalse);
      expect(calls, isEmpty);

      await lose(ConnectionNotificationService.instance);
      expect(calls, contains('initialize'));
      expect(calls.where((method) => method == 'show'), hasLength(1));

      links.dispose();
      await tester.pump(const Duration(seconds: 1));
    },
    skip: PushService.isSupported,
  );
}
