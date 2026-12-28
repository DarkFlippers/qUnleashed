// What the app does about a Bluetooth link that drops while it is in the
// background, on Android: it stays running while it waits for the Flipper, and
// says "Connection Lost" only once it failed to get the link back. #805.
//
// Both services are driven over a real [LinkService] on the fake client of
// `link_autoconnect_test.dart`, because what went wrong lay between them: the
// wait went on, and the service that kept the process alive had stopped.
import 'dart:async';

import 'package:flipperlib/flipperlib.dart' hide DateTime;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_foreground_task/flutter_foreground_task_platform_interface.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/connection/device_settings.dart';
import 'package:qunleashed/services/connection/foreground_service.dart';
import 'package:qunleashed/services/connection/known_devices.dart';
import 'package:qunleashed/services/connection/link_service.dart';
import 'package:qunleashed/services/connection/notification_service.dart';
import 'package:qunleashed/services/notifications/notification_center.dart';
import 'package:qunleashed/services/permissions/center.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'link_autoconnect_test.dart' show FakeDialClient;
import 'link_fixture.dart';

/// Android's side of the foreground service: whether it runs and what its
/// notification shows, by the rules of the plugin - an update with no buttons
/// given leaves the ones there are.
class FakeForegroundTask extends FlutterForegroundTaskPlatform {
  bool running = false;
  int starts = 0;
  int updates = 0;
  String? title;
  String? text;
  List<NotificationButton> buttons = const [];
  NotificationIcon? icon;
  TaskHandler? handler;

  void _show(
    String? title,
    String? text,
    List<NotificationButton>? buttons,
    Function? callback,
  ) {
    this.title = title ?? this.title;
    this.text = text ?? this.text;
    this.buttons = buttons ?? this.buttons;
    if (callback != null) callback();
  }

  /// A press on the one button, taken the way the plugin takes it: to the
  /// handler and nowhere else.
  void press() => handler?.onNotificationButtonPressed(buttons.single.id);

  @override
  void setTaskHandler(TaskHandler handler) => this.handler = handler;

  @override
  Future<bool> get isRunningService async => running;

  @override
  Future<void> startService({
    required AndroidNotificationOptions androidNotificationOptions,
    required IOSNotificationOptions iosNotificationOptions,
    required ForegroundTaskOptions foregroundTaskOptions,
    int? serviceId,
    List<ForegroundServiceTypes>? serviceTypes,
    required String notificationTitle,
    required String notificationText,
    NotificationIcon? notificationIcon,
    List<NotificationButton>? notificationButtons,
    String? notificationInitialRoute,
    Function? callback,
  }) async {
    running = true;
    starts++;
    icon = notificationIcon;
    _show(notificationTitle, notificationText, notificationButtons, callback);
  }

  @override
  Future<void> updateService({
    ForegroundTaskOptions? foregroundTaskOptions,
    String? notificationTitle,
    String? notificationText,
    NotificationIcon? notificationIcon,
    List<NotificationButton>? notificationButtons,
    String? notificationInitialRoute,
    Function? callback,
  }) async {
    updates++;
    _show(notificationTitle, notificationText, notificationButtons, callback);
  }

  @override
  Future<void> stopService() async => running = false;

  @override
  Future<NotificationPermission> checkNotificationPermission() async =>
      NotificationPermission.granted;

  @override
  Future<bool> get isIgnoringBatteryOptimizations async => true;
}

/// The states of one link, in the pairs flipperlib sends them in: the list of
/// sessions and the state of the one in front.
extension on FakeDialClient {
  void up(FlipperDevice device) => _report(device, connected: true);

  /// The link dropped and flipperlib is trying to get it back.
  void dropped(FlipperDevice device) => _report(device, reconnecting: true);

  void dialling(FlipperDevice device) => _report(device, connecting: true);

  /// No link and nothing in flight, which names no device.
  void gone({Object? reason = 'GATT 8'}) {
    reportSessions(const []);
    reportLink(
      FlipperConnectionState(
        mode: FlipperMode.disconnected,
        device: null,
        connected: false,
        closeReason: reason,
      ),
    );
  }

  void _report(
    FlipperDevice device, {
    bool connected = false,
    bool connecting = false,
    bool reconnecting = false,
  }) {
    reportSessions([
      held(device, connected: connected, connecting: !connected),
    ]);
    reportLink(
      FlipperConnectionState(
        mode: connected ? FlipperMode.rpc : FlipperMode.disconnected,
        device: device,
        connected: connected,
        connecting: connecting,
        reconnecting: reconnecting,
      ),
    );
  }
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final flipper = ble('b1');

  late FakeDialClient client;
  late LinkService links;

  setUp(() async {
    SharedPreferences.setMockInitialValues(const {});
    await rewindDeviceSettings(usbAuto: false, bleAuto: true);
    // Every wait is answered by the case.
    client = FakeDialClient()..waitsInRange = 0;
    addTearDown(client.close);
  });

  group('the service that keeps the app running', () {
    late FakeForegroundTask phone;
    late BleForegroundService service;

    setUp(() async {
      phone = FakeForegroundTask();
      final real = FlutterForegroundTaskPlatform.instance;
      FlutterForegroundTaskPlatform.instance = phone;
      addTearDown(() => FlutterForegroundTaskPlatform.instance = real);
      addTearDown(FlutterForegroundTask.resetStatic);
      const location = MethodChannel('flutter.baseflow.com/geolocator');
      messenger.setMockMethodCallHandler(location, (_) async => 0);
      addTearDown(() => messenger.setMockMethodCallHandler(location, null));

      links = linkServiceFor(client);
      addTearDown(links.dispose);
      service = BleForegroundService.forTest();
      addTearDown(service.stop);
      await service.start(
        client,
        permissions: PermissionCenter(),
        links: links,
      );
    });

    /// Connected, and then the app sent to the background.
    Future<void> connectedInBackground([FlipperDevice? device]) async {
      client.up(device ?? flipper);
      await settle();
      service.didChangeAppLifecycleState(AppLifecycleState.paused);
      expect(phone.running, isTrue, reason: 'premise');
    }

    /// The drop, and the one attempt to get it back that failed.
    Future<void> lostInBackground() async {
      await connectedInBackground();
      client.dropped(flipper);
      await pumpEventQueue();
      client.gone();
      await settle();
    }

    test('says connected while it is, with no button', () async {
      await connectedInBackground();

      expect(phone.title, 'Connected to b1');
      expect(phone.buttons, isEmpty);
      expect(
        phone.icon?.metaDataName,
        NotificationCenter.androidIconMetaData,
        reason: 'the plugin would take the launcher icon (#745)',
      );
    });

    test('says it is waiting as soon as the link drops', () async {
      await connectedInBackground();

      client.dropped(flipper);
      await pumpEventQueue();

      expect(phone.title, 'Waiting for Flipper…');
      expect(phone.text, 'Lost connection to b1');
      expect(phone.buttons.single.text, 'Stop waiting');
    });

    test('stays while the app waits for the Flipper it lost', () async {
      await lostInBackground();

      expect(client.waits.single.open, isTrue, reason: 'premise');
      expect(phone.running, isTrue);
      expect(phone.starts, 1, reason: 'one stopped cannot start again there');
      expect(phone.title, 'Waiting for Flipper…');
    });

    test('says connected again once the Flipper is back', () async {
      await lostInBackground();

      client.waits.single.answer(true);
      await pumpEventQueue();
      expect(client.dialled, ['ble:b1'], reason: 'premise');
      client.dialling(flipper);
      await pumpEventQueue();
      client.up(flipper);
      await settle();

      expect(phone.starts, 1);
      expect(phone.running, isTrue);
      expect(phone.title, 'Connected to b1');
      expect(phone.buttons, isEmpty);
    });

    test('stays through a dial that failed and the next wait', () async {
      await lostInBackground();
      client.connectThrows = StateError('GATT 133');

      client.waits.single.answer(true);
      await settle();
      await settle(forReconcile: false);

      expect(client.waits, hasLength(2), reason: 'premise');
      expect(phone.running, isTrue);
      expect(phone.starts, 1);
    });

    test('ends after the third dial refused in a row', () async {
      await connectedInBackground();
      client
        ..waitsInRange = 10
        ..connectThrows = StateError('GATT 133');
      client.gone();
      for (var i = 0; i < 6; i++) {
        await settle(forReconcile: false);
      }

      expect(client.dialled, hasLength(3), reason: 'premise');
      expect(phone.running, isFalse);
    });

    // flipperlib does this for a Flipper whose link kept dropping, and on a
    // phone with no Bluetooth.
    test('ends when the wait ends by itself', () async {
      await lostInBackground();

      client.waits.single.answer(false);
      await pumpEventQueue();

      expect(phone.running, isFalse);
    });

    test('ends with "Stop waiting" on the notification', () async {
      await lostInBackground();
      final wait = client.waits.single;

      phone.press();
      await pumpEventQueue();

      expect(wait.isCancelled, isTrue);
      expect(phone.running, isFalse);
      client.plugged();
      await settle();
      expect(client.waits, hasLength(1), reason: 'not waited for again');
    });

    test('the button calls off the attempt under way too', () async {
      await connectedInBackground();
      client.dropped(flipper);
      await pumpEventQueue();

      phone.press();
      await pumpEventQueue();
      expect(client.disconnects, ['ble:b1']);
      client.gone(reason: null);
      await settle();

      expect(phone.running, isFalse);
      expect(client.waits, isEmpty);
    });

    test('a press that comes after the link is back does nothing', () async {
      await lostInBackground();
      final id = phone.buttons.single.id;
      client.up(flipper);
      await pumpEventQueue();

      phone.handler!.onNotificationButtonPressed(id);
      await pumpEventQueue();

      expect(client.disconnects, isEmpty);
      expect(phone.running, isTrue);
    });

    test('ends at once when the user disconnects', () async {
      await connectedInBackground();

      await links.disconnectDevice(flipper, id: 'b1', link: FlipperLink.ble);
      client.gone(reason: 'disconnect requested');
      await pumpEventQueue();

      expect(phone.running, isFalse);
    });

    test('ends when auto-connect is switched off', () async {
      await lostInBackground();

      await DeviceSettings.instance.setAutoConnectBle(false);
      await settle();

      expect(phone.running, isFalse);
    });

    // The app goes on to wait for the remembered Flipper, as it does whenever
    // it holds nothing, but that is not the link that ended here.
    test('ends with a cable, whatever Bluetooth waits for', () async {
      await KnownDevicesStore.instance.remember(flipper);
      await connectedInBackground(usb('A'));

      client.gone(reason: 'usb removed');
      await settle();

      expect(client.waits.single.open, isTrue, reason: 'premise');
      expect(phone.running, isFalse);
    });

    test('is not started for a Flipper that was not connected', () async {
      await KnownDevicesStore.instance.remember(flipper);
      client.plugged();
      await settle();

      expect(client.waits.single.open, isTrue, reason: 'premise');
      expect(phone.starts, 0);
    });

    test('is not started again by a wait after the one that ended', () async {
      await lostInBackground();
      client.waits.single.answer(false);
      await pumpEventQueue();
      service.didChangeAppLifecycleState(AppLifecycleState.resumed);

      client.plugged();
      await settle();

      expect(client.waits, hasLength(2), reason: 'premise');
      expect(phone.starts, 1);
    });

    // LinkService tells its listeners of every scan result and every change of
    // a row, and each of these would be a call to Android.
    test('sends its notification only when it changed', () async {
      await lostInBackground();
      final before = phone.updates;

      client.plugged();
      await settle();

      expect(phone.updates, before);
    });
  });

  group('the "Connection Lost" notification', () {
    const channel = MethodChannel('dexterous.com/flutter/local_notifications');
    late List<MethodCall> calls;
    late ConnectionNotificationService service;

    List<Object?> bodies() => [
      for (final call in calls)
        if (call.method == 'show') (call.arguments as Map)['body'],
    ];

    /// In the background with [flipper] connected. Run on the fake clock of
    /// `testWidgets`: the notification waits two seconds of it.
    Future<void> connected(
      WidgetTester tester, {
      bool isIOS = false,
      AppLifecycleState app = AppLifecycleState.paused,
    }) async {
      calls = [];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return call.method == 'initialize' ? true : null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      await NotificationCenter.instance.initialize(requestPermissions: false);

      links = LinkService.forTest(client);
      service = ConnectionNotificationService.forTest(isIOS: isIOS);
      await service.start(
        client,
        permissions: PermissionCenter(),
        links: links,
      );
      service.didChangeAppLifecycleState(app);
      client.up(flipper);
      await tester.pump(const Duration(seconds: 1));
    }

    /// Lets everything run out, so that no timer is left for the test binding
    /// to complain about.
    Future<void> end(WidgetTester tester) async {
      service.stop();
      links.dispose();
      await tester.pump(const Duration(seconds: 1));
    }

    testWidgets('is not sent while the app is getting the link back', (
      tester,
    ) async {
      await connected(tester);

      client.dropped(flipper);
      await tester.pump(const Duration(milliseconds: 600));
      client.dialling(flipper);
      await tester.pump(const Duration(seconds: 80));
      client.up(flipper);
      await tester.pump(const Duration(seconds: 5));

      expect(bodies(), isEmpty);
      await end(tester);
    });

    testWidgets('is sent once that attempt has failed', (tester) async {
      await connected(tester);

      client.dropped(flipper);
      await tester.pump(const Duration(seconds: 80));
      client.gone();
      await tester.pump(const Duration(seconds: 3));

      expect(bodies(), ['Lost connection to b1']);
      await end(tester);
    });

    testWidgets('is sent for a link nobody tries to get back', (tester) async {
      await connected(tester);

      client.gone();
      await tester.pump(const Duration(seconds: 3));

      expect(bodies(), ['Lost connection to b1']);
      await end(tester);
    });

    testWidgets('is sent once for one loss', (tester) async {
      await connected(tester);
      client.gone();
      await tester.pump(const Duration(seconds: 3));

      client.dialling(flipper);
      await tester.pump(const Duration(seconds: 3));
      client.gone(reason: null);
      await tester.pump(const Duration(seconds: 3));

      expect(bodies(), hasLength(1));
      await end(tester);
    });

    testWidgets('is held back by a dial that starts before it', (tester) async {
      await connected(tester);
      client.gone();
      await tester.pump(const Duration(seconds: 1));

      client.dialling(flipper);
      await tester.pump(const Duration(seconds: 20));
      expect(bodies(), isEmpty);
      client.gone(reason: null);
      await tester.pump(const Duration(seconds: 3));

      expect(bodies(), hasLength(1));
      await end(tester);
    });

    testWidgets('is taken down when the link is up again', (tester) async {
      await connected(tester);
      client.gone();
      await tester.pump(const Duration(seconds: 3));
      calls.clear();

      client.up(flipper);
      await tester.pump(const Duration(seconds: 1));

      expect(calls.map((c) => c.method), ['cancel']);
      await end(tester);
    });

    testWidgets('is not sent for a link the user ended', (tester) async {
      await connected(tester);

      unawaited(
        links.disconnectDevice(flipper, id: 'b1', link: FlipperLink.ble),
      );
      client.gone(reason: 'disconnect requested');
      await tester.pump(const Duration(seconds: 3));

      expect(bodies(), isEmpty);
      await end(tester);
    });

    testWidgets('is sent after the user ended another link', (tester) async {
      await connected(tester);

      unawaited(
        links.disconnectDevice(ble('b2'), id: 'b2', link: FlipperLink.ble),
      );
      client.gone();
      await tester.pump(const Duration(seconds: 3));

      expect(bodies(), hasLength(1));
      await end(tester);
    });

    testWidgets('is not sent with the app open', (tester) async {
      await connected(tester, app: AppLifecycleState.resumed);

      client.gone();
      await tester.pump(const Duration(seconds: 3));

      expect(bodies(), isEmpty);
      await end(tester);
    });

    // iOS suspends the app seconds after the drop, so what is not said then is
    // not said.
    testWidgets('does not wait for the attempt on iOS', (tester) async {
      await connected(tester, isIOS: true);

      client.dropped(flipper);
      await tester.pump(const Duration(milliseconds: 600));
      client.dialling(flipper);
      await tester.pump(const Duration(milliseconds: 1500));
      expect(bodies(), hasLength(1));
      client.gone();
      await tester.pump(const Duration(seconds: 3));

      expect(bodies(), hasLength(1));
      await end(tester);
    });
  });
}
