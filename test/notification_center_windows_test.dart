// The center on Windows: the group a notification cannot be taken down without,
// and a start the plugin reports as failed. #871.
//
// A file of its own: `NotificationCenter` is a singleton for the life of the
// process, and this case needs one that nothing has brought up.
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/notifications/notification_center.dart';

/// The real one loads a DLL.
class _Plugin extends FlutterLocalNotificationsWindows {
  bool starts = false;
  WindowsInitializationSettings? settings;

  @override
  Future<bool> initialize({
    required WindowsInitializationSettings settings,
    DidReceiveNotificationResponseCallback? onDidReceiveNotificationResponse,
  }) async {
    this.settings = settings;
    return starts;
  }
}

void main() {
  testWidgets('comes up with a group, and not when the plugin does not', (
    tester,
  ) async {
    final plugin = _Plugin();
    FlutterLocalNotificationsPlatform.instance = plugin;
    final center = NotificationCenter.instance;

    await expectLater(center.initialize(), throwsStateError);
    expect(center.isReady, isFalse);

    plugin.starts = true;
    await center.initialize();
    expect(center.isReady, isTrue);
    expect(plugin.settings?.groupName, isNotEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
