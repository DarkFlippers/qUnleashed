// The notification center on Linux, whose plugin has no launch details. #865.
//
// A file of its own: `NotificationCenter` is a singleton for the life of the
// process, and this case needs one that nothing has brought up.
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/notifications/notification_center.dart';

void main() {
  testWidgets(
    'the notification center comes up and takes a tap handler on Linux, whose '
    'plugin has no launch details',
    (tester) async {
      FlutterLocalNotificationsPlatform.instance = _LikeLinux();

      await NotificationCenter.instance.handleTaps((_) {});

      expect(NotificationCenter.instance.isReady, isTrue);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );
}

/// What the Linux plugin inherits from the platform interface and does not
/// override, `getNotificationAppLaunchDetails` among it, which throws
/// `UnimplementedError`. The real plugin cannot stand in: constructing it
/// loads `libc.so.6`, which only a Linux host has.
class _LikeLinux extends FlutterLocalNotificationsPlatform {}
