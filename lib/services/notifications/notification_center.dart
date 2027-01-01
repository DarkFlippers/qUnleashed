import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../localization/l10n.dart';
import '../logging.dart';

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
  Future<void>? _initializing;

  void Function(String? payload)? _onTap;

  /// A tap that came before [handleTaps] had a handler for it.
  NotificationResponse? _untaken;

  FlutterLocalNotificationsPlugin get plugin => _plugin;

  bool get isReady => _initialized;

  /// Brings the plugin up, once: a second caller waits for the first, and one
  /// that comes after a failure tries again. Any caller may be the first,
  /// because nothing here depends on which one it is. #872.
  Future<void> initialize() async {
    if (_initialized) return;
    await (_initializing ??= _bringUp().whenComplete(
      () => _initializing = null,
    ));
  }

  /// Gives [onTap] the payload of each notification tapped from now on, and of
  /// one tapped before, which can be what started the app.
  Future<void> handleTaps(void Function(String? payload) onTap) async {
    await initialize();
    // Not asked on Linux, whose plugin has no launch details: the call falls
    // through to the platform interface there, which throws
    // `UnimplementedError`. The plugin's own example skips it on Linux too.
    // #865.
    final launch = defaultTargetPlatform == TargetPlatform.linux
        ? null
        : await _plugin.getNotificationAppLaunchDetails();
    // One of the two: on Android, a tap while the app runs shows up in the
    // launch details as well.
    final first =
        _untaken ??
        ((launch?.didNotificationLaunchApp ?? false)
            ? launch?.notificationResponse
            : null);
    _untaken = null;
    _onTap = onTap;
    if (first != null) onTap(first.payload);
  }

  void _tapped(NotificationResponse response) {
    final onTap = _onTap;
    if (onTap == null) {
      _untaken = response;
    } else {
      onTap(response.payload);
    }
  }

  Future<void> _bringUp() async {
    // Nothing is asked for here: [_askPermission] does that, for Android too.
    const darwin = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    );
    final settings = InitializationSettings(
      android: const AndroidInitializationSettings(androidIcon),
      iOS: darwin,
      macOS: darwin,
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
      onDidReceiveNotificationResponse: _tapped,
    );

    // A failed ask is not a failed start: the permission can be there already,
    // and on Android the plugin throws here whenever no activity is attached.
    try {
      await _askPermission();
    } catch (error) {
      LogService.warn('[Notifications] permission not asked: $error');
    }

    _initialized = true;
  }

  Future<void> _askPermission() async {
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
}
