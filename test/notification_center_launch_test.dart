// A notification that started the app: the center hands it to push's tap
// handler, whoever brought the center up. #872. Linux is the one place the
// center does not ask, and `notification_center_linux_test.dart` says why.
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

  testWidgets('the notification that started the app reaches the tap handler', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => switch (call.method) {
        'initialize' => true,
        'getNotificationAppLaunchDetails' => {
          'notificationLaunchedApp': true,
          'notificationResponse': {
            'notificationResponseType': 0,
            'payload': 'firmware',
          },
        },
        _ => null,
      },
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    final taps = <String?>[];

    // The connection notifier gets there first, with no handler to give.
    await NotificationCenter.instance.initialize();
    expect(taps, isEmpty);
    await NotificationCenter.instance.handleTaps(taps.add);

    expect(taps, ['firmware']);
  });
}
