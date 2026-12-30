import 'dart:async';
import 'dart:io';

import 'package:flipperlib/flipperlib.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:window_manager/window_manager.dart';

import '../guarded.dart';
import '../localization/l10n.dart';
import '../notifications/notification_center.dart';
import '../notifications/push_service.dart';
import '../permissions/center.dart';
import '../permissions/permission.dart';
import 'link_service.dart';

/// Says that the connection to the Flipper is lost, while the app is in the
/// background.
///
/// Lost, and not only dropped: flipperlib tries once to get a dropped link
/// back, and one that comes back is nothing to report (#805). iOS is the
/// exception, and [_onState] says why. What the app does after that, waiting
/// for the Flipper to come in range, can take any time, so the notification
/// does not wait for it and is taken down again when the link is up. Windows
/// keeps it in the Action Center all the same: cancelling there removes a
/// notification only for an app with a package identity, and the installed
/// app has none.
class ConnectionNotificationService
    with WidgetsBindingObserver, WindowListener {
  static final ConnectionNotificationService instance =
      ConnectionNotificationService._();
  ConnectionNotificationService._({
    bool? isDesktop,
    bool? isIOS,
    bool? pushRuns,
  }) : _isDesktop =
           isDesktop ??
           (Platform.isMacOS || Platform.isWindows || Platform.isLinux),
       _isIOS = isIOS ?? Platform.isIOS,
       _pushRuns = pushRuns ?? PushService.isSupported;

  /// A service of its own, on a phone unless [isDesktop], where push runs: it
  /// leaves [NotificationCenter] alone, so a test brings it up itself.
  @visibleForTesting
  factory ConnectionNotificationService.forTest({
    bool isIOS = false,
    bool isDesktop = false,
  }) => ConnectionNotificationService._(
    isDesktop: isDesktop,
    isIOS: isIOS,
    pushRuns: true,
  );

  static const int _notificationId = 2001;
  static const _channelId = 'connection_errors';
  static const _debounce = Duration(seconds: 2);

  static NotificationDetails get _details => NotificationDetails(
    android: AndroidNotificationDetails(
      _channelId,
      l10n.notificationChannelConnectionErrors,
      channelDescription: l10n.notificationChannelConnectionErrorsDescription,
      importance: Importance.high,
      priority: Priority.high,
    ),
    iOS: DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: false,
      presentSound: false,
      threadIdentifier: _channelId,
    ),
    macOS: DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: false,
      presentSound: false,
      threadIdentifier: _channelId,
    ),
    linux: LinuxNotificationDetails(urgency: LinuxNotificationUrgency.normal),
    windows: WindowsNotificationDetails(),
  );

  FlutterLocalNotificationsPlugin get _plugin =>
      NotificationCenter.instance.plugin;

  bool _started = false;
  AppLifecycleState _lifecycleState = AppLifecycleState.resumed;
  bool _windowFocused = true;

  StreamSubscription<FlipperConnectionState>? _sub;
  Timer? _debounceTimer;

  /// The Flipper of the last link that was up, until its loss has been dealt
  /// with. Kept because the state that reports the loss names no device.
  FlipperDevice? _device;

  final bool _isDesktop;
  final bool _isIOS;

  final bool _pushRuns;

  /// The notification permission, read at post time and not cached here.
  ///
  /// `PermissionCenter` is the one store for this, and reading it rather than
  /// keeping an answer of our own is what makes a *later* grant work: `record`
  /// never downgrades a known outcome, `refresh()` re-probes on resume, and a
  /// grant clears the notice. A boolean kept here would hold the refusal for
  /// the life of the process, so a user who turned notifications on in system
  /// settings and came back would get silence for ever - a quieter version of
  /// the bug this gate exists to fix.
  late PermissionCenter _permissions;

  late LinkService _links;

  /// [links] says whether it was the user who ended the link.
  Future<void> start(
    FlipperClient client, {
    required PermissionCenter permissions,
    required LinkService links,
  }) async {
    if (_started) return;
    _started = true;
    _permissions = permissions;
    _links = links;

    WidgetsBinding.instance.addObserver(this);

    if (_isDesktop) {
      await windowManager.ensureInitialized();
      windowManager.addListener(this);
      _windowFocused = await windowManager.isFocused();
    }

    // A home-screen widget can have connected it before the app was opened.
    _device = client.connectedDevice;
    _sub = client.connectionStream.listen(_onState);

    // Where push runs, `PushService.start` brings the center up, and it has to
    // be the one: it passes the tap handler, and the center keeps the settings
    // of its first caller only. It gets there only once Firebase is up, so
    // where Firebase fails, as on a checkout without secrets, nothing brings
    // the center up and nothing is posted. Where push does not run, on Windows
    // and Linux, this does. #865. A throw here reaches bootstrap's `guarded`.
    if (!_pushRuns) {
      await NotificationCenter.instance.initialize();
    }
  }

  void stop() {
    if (!_started) return;
    _started = false;

    WidgetsBinding.instance.removeObserver(this);
    if (_isDesktop) windowManager.removeListener(this);

    _sub?.cancel();
    _sub = null;
    _debounceTimer?.cancel();
    _debounceTimer = null;
  }

  // On desktop: hidden to tray fires AppLifecycleState.hidden;
  // another app focused fires AppLifecycleState.inactive (or onWindowBlur).
  bool get _isInForeground {
    if (_isDesktop) {
      return _windowFocused &&
          _lifecycleState != AppLifecycleState.hidden &&
          _lifecycleState != AppLifecycleState.paused;
    }
    return _lifecycleState == AppLifecycleState.resumed;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycleState = state;
  }

  @override
  void onWindowFocus() => _windowFocused = true;

  @override
  void onWindowBlur() => _windowFocused = false;

  void _onState(FlipperConnectionState state) {
    if (state.connected) {
      _device = state.device;
      _debounceTimer?.cancel();
      if (NotificationCenter.instance.isReady) {
        unawaited(
          guarded(
            '[Notifications] cancel the connection-lost notification',
            () => _plugin.cancel(id: _notificationId),
          ),
        );
      }
      return;
    }

    final device = _device;
    if (device == null) return;

    // The app is getting the link back. Not waited out on iOS, which suspends
    // the app seconds after the drop: it would then say so only when it is
    // opened again, if at all.
    if (!_isIOS && (state.reconnecting || state.connecting)) {
      _debounceTimer?.cancel();
      return;
    }

    if (_debounceTimer?.isActive ?? false) return;
    _debounceTimer = Timer(_debounce, () {
      _device = null;
      if (!_isInForeground && !_links.letGoByUser(device)) {
        // The timer callback is the last frame there is, so a rejection from
        // `show` has no call site left to catch it and goes to the zone as a
        // fatal (QUNLEASHED-1Y).
        //
        // What is left for `guarded` to catch is the *residue*: a plugin bug, a
        // channel that failed, an authorisation revoked after we asked. The
        // one refusal that was producing all the volume - the user having said
        // no - never reaches here any more, because `_show` returns early on a
        // denied permission. That matters for the level: `guarded` fixes it at
        // `error`, which `Telemetry._reportGuarded` turns into a
        // `captureEvent` fingerprinted on the label, so a predictable
        // per-disconnect refusal arriving here would be a permanently-open
        // issue accruing an event per disconnect. The residue genuinely earns
        // that level; the refusal never did.
        unawaited(
          guarded(
            '[Notifications] show the connection-lost notification',
            () => _show(device.name),
          ),
        );
      }
    });
  }

  Future<void> _show(String deviceName) async {
    if (!NotificationCenter.instance.isReady) return;
    // Silently, and before the `_details` getter builds five platform objects.
    // `isDenied` and not `shouldNotice`: a dismissal is a statement about the
    // notice and never about the cause, and this suppresses a competing
    // explanation, which is the distinction `PermissionCenter` names.
    //
    // Letting the post fail instead would be one record per disconnect, for a
    // user whose own setting is working exactly as they set it. #442.
    if (_permissions.isDenied(AppPermission.pushNotifications)) return;
    await _plugin.show(
      id: _notificationId,
      title: l10n.notificationConnectionLostTitle,
      body: l10n.notificationConnectionLostBody(deviceName),
      notificationDetails: _details,
    );
  }
}
