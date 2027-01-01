import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../localization/l10n.dart';

class NotificationCenter {
  NotificationCenter._();
  static final NotificationCenter instance = NotificationCenter._();

  /// The drawable Android shows as a notification's icon.
  static const String androidIcon = 'ic_notification';

  /// The manifest's meta-data that names [androidIcon]. The comment there says
  /// who reads it.
  static const String androidIconMetaData =
      'com.google.firebase.messaging.default_notification_icon';

  static const String _windowsAppName = 'qUnleashed';
  static const String _windowsAppUserModelId = 'com.darkflippers.qunleashed';
  static const String _windowsGuid = 'd3b5f2a1-7c4e-4b9a-9f1e-2a6c8d0e4f71';

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  bool _initialized = false;

  FlutterLocalNotificationsPlugin get plugin => _plugin;

  bool get isReady => _initialized;

  Future<void> initialize({
    bool requestPermissions = true,
    void Function(String? payload)? onNotificationTap,
  }) async {
    if (_initialized) return;

    final settings = InitializationSettings(
      android: const AndroidInitializationSettings(androidIcon),
      iOS: DarwinInitializationSettings(
        requestAlertPermission: requestPermissions,
        requestBadgePermission: false,
        requestSoundPermission: false,
      ),
      macOS: DarwinInitializationSettings(
        requestAlertPermission: requestPermissions,
        requestBadgePermission: false,
        requestSoundPermission: false,
      ),
      linux: LinuxInitializationSettings(
        defaultActionName: l10n.notificationOpenAction,
      ),
      windows: const WindowsInitializationSettings(
        appName: _windowsAppName,
        appUserModelId: _windowsAppUserModelId,
        guid: _windowsGuid,
      ),
    );

    await _plugin.initialize(
      settings: settings,
      onDidReceiveNotificationResponse: (response) {
        onNotificationTap?.call(response.payload);
      },
    );

    // Not asked on Linux, whose plugin has no launch details: the call falls
    // through to the platform interface there, which throws
    // `UnimplementedError`, and the center would never be ready. The plugin's
    // own example skips it on Linux too. #865.
    final launchDetails = defaultTargetPlatform == TargetPlatform.linux
        ? null
        : await _plugin.getNotificationAppLaunchDetails();
    if (launchDetails?.didNotificationLaunchApp ?? false) {
      onNotificationTap?.call(launchDetails?.notificationResponse?.payload);
    }

    if (requestPermissions) {
      await _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()
          ?.requestNotificationsPermission();
      await _plugin
          .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin
          >()
          ?.requestPermissions(alert: true, badge: false, sound: false);
      await _plugin
          .resolvePlatformSpecificImplementation<
            MacOSFlutterLocalNotificationsPlugin
          >()
          ?.requestPermissions(alert: true, badge: false, sound: false);
    }

    _initialized = true;
  }
}
