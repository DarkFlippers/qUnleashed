// A tap that comes while the center is up and push has not given its handler
// yet: Firebase is what it waits for in between. #872.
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

  testWidgets('a tap before there is a handler is kept for it, once', (
    tester,
  ) async {
    Map<String, Object> response(String payload) => {
      'notificationResponseType': 0,
      'payload': payload,
    };
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => switch (call.method) {
        'initialize' => true,
        // Android calls such a tap the one that started the app too, so the
        // center must take one of the two. Another payload tells them apart.
        'getNotificationAppLaunchDetails' => {
          'notificationLaunchedApp': true,
          'notificationResponse': response('launch'),
        },
        _ => null,
      },
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    Future<void> tap(String payload) => messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(
        MethodCall('didReceiveNotificationResponse', response(payload)),
      ),
      (_) {},
    );
    final taps = <String?>[];

    await NotificationCenter.instance.initialize();
    await tap('early');
    await NotificationCenter.instance.handleTaps(taps.add);
    expect(taps, ['early']);

    await tap('later');
    expect(taps, ['early', 'later']);
  });
}
