// "Connection Lost" is posted by a plugin the notifier brought up itself: push
// does not run on Windows and Linux (#865), and where it does, it can fail
// before it gets to the plugin (#872).
//
// A file of its own, with one case: `NotificationCenter` is a singleton for
// the life of the process, and this needs one that nothing has brought up.
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/connection/link_service.dart';
import 'package:qunleashed/services/connection/notification_service.dart';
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
  final flipper = ble('b1');

  // The plugin is the Android one over a mocked channel, because a test runs
  // as Android. `notification_center_linux_test.dart` has the one difference
  // Linux makes to the center.
  testWidgets(
    '"Connection Lost" is posted by a plugin the notifier brought up',
    (tester) async {
      SharedPreferences.setMockInitialValues(const {});
      await rewindDeviceSettings(usbAuto: false, bleAuto: true);
      final client = FakeDialClient()..waitsInRange = 0;
      addTearDown(client.close);
      final links = LinkService.forTest(client);

      final calls = <String>[];
      var failing = false;
      messenger.setMockMethodCallHandler(notifications, (call) async {
        calls.add(call.method);
        if (failing) throw PlatformException(code: 'failed');
        return call.method == 'initialize' ? true : null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(notifications, null),
      );
      AndroidFlutterLocalNotificationsPlugin.registerWith();

      final service = ConnectionNotificationService.forTest();
      Future<void> start() =>
          service.start(client, permissions: PermissionCenter(), links: links);
      Future<void> lose() async {
        service.didChangeAppLifecycleState(AppLifecycleState.paused);
        client.up(flipper);
        await tester.pump(const Duration(seconds: 1));
        client.gone();
        await tester.pump(const Duration(seconds: 3));
        service.stop();
      }

      // A plugin that did not come up is not posted to.
      failing = true;
      await expectLater(start(), throwsA(isA<PlatformException>()));
      await lose();
      expect(calls, ['initialize']);

      failing = false;
      await start();
      await lose();
      expect(calls.where((method) => method == 'show'), hasLength(1));

      links.dispose();
      await tester.pump(const Duration(seconds: 1));
    },
  );
}
