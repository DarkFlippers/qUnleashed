// Bringing the notification center up when something fails on the way. #872.
//
// A file of its own: `NotificationCenter` is a singleton for the life of the
// process, and this case needs one that nothing has brought up.
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/notifications/notification_center.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel('dexterous.com/flutter/local_notifications');

  testWidgets(
    'a failed start can be tried again, callers share one, and a failed '
    'permission ask does not fail it',
    (tester) async {
      var starts = 0;
      var asks = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'initialize':
            if (++starts == 1) throw PlatformException(code: 'failed');
            return true;
          // What Android's plugin does with no activity attached.
          case 'requestNotificationsPermission':
            asks++;
            throw PlatformException(code: 'error');
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      final center = NotificationCenter.instance;

      await expectLater(center.initialize(), throwsA(isA<PlatformException>()));
      expect(center.isReady, isFalse);

      await Future.wait([center.initialize(), center.initialize()]);
      expect(center.isReady, isTrue);
      await center.initialize();
      expect(starts, 2);
      expect(asks, 1);
    },
  );
}
