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
import 'package:qunleashed/services/guarded.dart';
import 'package:qunleashed/services/home_widget/cold_link.dart';
import 'package:qunleashed/services/notifications/notification_center.dart';
import 'package:qunleashed/services/permissions/center.dart';
import 'package:qunleashed/services/permissions/permission.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'link_autoconnect_test.dart' show FakeDialClient;
import 'link_fixture.dart';
import 'source_code.dart';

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

  /// When set, an update fails with it.
  Object? updateThrows;

  /// When set, an update is not answered before the case completes it.
  Completer<void>? holdsUpdate;

  /// When set, the notification prompt stays open until the case answers it.
  Completer<NotificationPermission>? prompt;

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
    buttons = const [];
    handler = null;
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
    await holdsUpdate?.future;
    if (updateThrows case final error?) throw error;
    _show(notificationTitle, notificationText, notificationButtons, callback);
  }

  @override
  Future<void> stopService() async => running = false;

  @override
  Future<NotificationPermission> checkNotificationPermission() async =>
      await prompt?.future ?? NotificationPermission.granted;

  @override
  Future<bool> get isIgnoringBatteryOptimizations async => true;
}

/// The states of one link, in the pairs flipperlib sends them in: the list of
/// sessions and the state of the one in front.
extension LinkStates on FakeDialClient {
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

    /// A new service in place of the one there is, as a new process has.
    Future<void> startAnew({LinkService? from}) async {
      service.stop();
      service = BleForegroundService.forTest();
      await service.start(
        client,
        permissions: PermissionCenter(),
        links: from ?? links,
      );
      await pumpEventQueue();
    }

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
      addTearDown(() => service.stop());
      await startAnew();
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
      expect(phone.updates, 0, reason: 'it was started with all of this');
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

    // flipperlib does this for a Flipper whose link kept dropping, on a phone
    // with no Bluetooth, and when the wait itself fails.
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

      expect(links.letGoByUser(flipper), isFalse);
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

    // A home-screen widget dials past LinkService, and flipperlib calls the
    // wait for that Flipper off first. The app is in the background then, so
    // a service stopped here would leave the new link without one.
    test('stays when a connect calls the wait off', () async {
      await lostInBackground();

      unawaited(client.waits.single.cancel());
      await pumpEventQueue();
      expect(phone.running, isTrue);
      client.dialling(flipper);
      await pumpEventQueue();
      client.gone(reason: null);
      await settle();

      expect(phone.running, isTrue);
      expect(phone.starts, 1);
      expect(client.waits.last.open, isTrue, reason: 'waited for again');
      expect(client.waits, hasLength(2));
    });

    // flipperlib goes ahead with the connect when the wait does not let go.
    test('waits again when the dial fails before the old wait ends', () async {
      await lostInBackground();
      final old = client.waits.single..letsGoSlowly = true;

      unawaited(old.cancel());
      client.dialling(flipper);
      await pumpEventQueue();
      client.gone(reason: null);
      await settle();
      old.answer(false);
      await pumpEventQueue();

      expect(client.waits, hasLength(2));
      expect(client.waits.last.open, isTrue);
      expect(phone.running, isTrue);
    });

    test('waits for a Flipper a widget connected after a Disconnect', () async {
      await KnownDevicesStore.instance.remember(flipper);
      await links.disconnectDevice(flipper, id: 'b1', link: FlipperLink.ble);
      // Its ping gets no answer from this fake; the dial is what counts.
      await ColdLink.instance.ensureConnected(client, links: links);
      expect(client.dialled, ['ble:b1'], reason: 'premise');

      await lostInBackground();

      expect(client.waits.single.open, isTrue);
      expect(phone.running, isTrue);
    });

    test('waits after a link that came up since a wait gave up', () async {
      await lostInBackground();
      client.waits.single.answer(false);
      await pumpEventQueue();
      expect(phone.running, isFalse, reason: 'premise');
      service.didChangeAppLifecycleState(AppLifecycleState.resumed);

      await lostInBackground();

      expect(phone.running, isTrue);
    });

    // With auto-connect off nothing is waited for, so what holds the service
    // here is flipperlib's own attempt and nothing else.
    test('stays for the attempt to get the link back by itself', () async {
      await DeviceSettings.instance.setAutoConnectBle(false);
      await connectedInBackground();

      client.dropped(flipper);
      await settle();
      expect(phone.running, isTrue);
      client.gone();
      await settle();

      expect(phone.running, isFalse);
    });

    // As in `widgetMain()`, where the preferences would allow a wait and
    // nobody is there to wait.
    test('ends with the link while LinkService is not started', () async {
      await startAnew(from: LinkService.instance);
      await connectedInBackground();

      client.gone();
      await settle();

      expect(phone.running, isFalse);
    });

    test('ends when connecting by itself is suspended', () async {
      await lostInBackground();

      links.suspended = true;
      await pumpEventQueue();

      expect(phone.running, isFalse);
    });

    test('says so when Bluetooth is off', () async {
      await lostInBackground();

      client.waits.single.radioOn.value = false;
      await pumpEventQueue();
      expect(phone.title, 'Bluetooth unavailable');
      expect(phone.running, isTrue);
      client.waits.single.radioOn.value = true;
      await pumpEventQueue();

      expect(phone.title, 'Waiting for Flipper…');
    });

    // flipperlib keeps the first link up while it dials the second.
    test('says connected while another Flipper is dialled', () async {
      final other = ble('b2');
      client.up(flipper);
      await settle();

      client.gone(reason: null);
      client.sessions = [
        held(flipper, active: false),
        held(other, connected: false, connecting: true),
      ];
      client.reportLink(
        FlipperConnectionState(
          mode: FlipperMode.disconnected,
          device: other,
          connected: false,
          connecting: true,
        ),
      );
      await pumpEventQueue();

      expect(phone.title, 'Connected to b1');
      expect(phone.buttons, isEmpty);
    });

    test('names the lost Flipper while another one is dialled', () async {
      await lostInBackground();

      client.dialling(ble('b2'));
      await pumpEventQueue();

      expect(phone.text, 'Lost connection to b1');
    });

    test('names the Flipper it lost with another one still up', () async {
      await connectedInBackground();

      client.gone();
      client.sessions = [held(ble('b2'), active: false)];
      await pumpEventQueue();

      expect(phone.title, 'Waiting for Flipper…');
      expect(phone.text, 'Lost connection to b1');
    });

    // Android would not let it start again.
    test('is not stopped for a link that is back by then', () async {
      await DeviceSettings.instance.setAutoConnectBle(false);
      await connectedInBackground();
      final update = phone.holdsUpdate = Completer();
      client.dropped(flipper);
      await pumpEventQueue();
      client.gone();
      await settle();

      client.up(flipper);
      await settle();
      update.complete();
      await pumpEventQueue();

      expect(phone.running, isTrue);
      expect(phone.starts, 1);
    });

    test('stays for a link behind the one that ended', () async {
      await connectedInBackground(usb('A'));

      client.gone(reason: 'usb removed');
      client.sessions = [held(flipper, active: false)];
      await pumpEventQueue();

      expect(phone.running, isTrue);
    });

    test('started while waiting, it has the button', () async {
      service.didChangeAppLifecycleState(AppLifecycleState.paused);
      client.up(flipper);
      await settle();
      client.gone();
      await settle();
      expect(phone.running, isFalse, reason: 'Android refuses it there');

      service.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await pumpEventQueue();
      expect(phone.title, 'Waiting for Flipper…');
      phone.press();
      await pumpEventQueue();

      expect(client.waits.single.isCancelled, isTrue);
      expect(phone.running, isFalse);
    });

    test('ends when the link went while Android asked the user', () async {
      phone.prompt = Completer();
      await DeviceSettings.instance.setAutoConnectBle(false);
      client.up(flipper);
      await settle();
      client.gone();
      await settle();

      phone.prompt!.complete(NotificationPermission.granted);
      await pumpEventQueue();

      expect(phone.starts, 1, reason: 'premise');
      expect(phone.running, isFalse);
    });

    test('one left over from another process ends without a link', () async {
      phone.running = true;

      await startAnew();

      expect(phone.running, isFalse);
    });

    test('one left over is taken on for the link there is', () async {
      phone.running = true;
      client.sessions = [held(flipper)];

      await startAnew();
      expect(phone.running, isTrue);
      expect(phone.title, 'Connected to b1');
      client.dropped(flipper);
      await pumpEventQueue();
      phone.press();
      await pumpEventQueue();

      expect(client.disconnects, ['ble:b1']);
    });

    // Android starts it again after the process died, with this handler in it
    // and no app.
    test('ends itself when Android brings it back alone', () async {
      await lostInBackground();
      final handler = phone.handler!;

      await handler.onStart(DateTime.now(), TaskStarter.developer);
      expect(phone.running, isTrue);
      await handler.onStart(DateTime.now(), TaskStarter.system);

      expect(phone.running, isFalse);
    });

    // Without it a release build drops the function, and the button does
    // nothing there and only there.
    test('keeps its button handler in a release build', () {
      expect(
        readSource('lib/services/connection/foreground_service.dart'),
        contains("@pragma('vm:entry-point')\nvoid _handleButtons()"),
      );
    });

    test('sends an update again after one that failed', () async {
      await connectedInBackground();
      phone.updateThrows = StateError('refused');
      client.dropped(flipper);
      await pumpEventQueue();
      expect(phone.title, 'Connected to b1', reason: 'premise');

      phone.updateThrows = null;
      client.gone();
      await settle();

      expect(phone.title, 'Waiting for Flipper…');
    });

    // LinkService tells its listeners of every refresh of the cables and every
    // change of a row, and each of these would be a call to Android.
    test('sends its notification only when it changed', () async {
      await lostInBackground();
      final before = phone.updates;

      client.plugged();
      await settle();

      expect(phone.updates, before);
    });
  });

  // On the fake clock of `testWidgets`, so everything that starts a timer is
  // made in the case itself.
  group('the time it stays for a lost Flipper', () {
    const limit = BleForegroundService.waitLimit;
    const almost = Duration(minutes: 29);
    late FakeForegroundTask phone;
    late BleForegroundService service;

    void app(AppLifecycleState state) =>
        service.didChangeAppLifecycleState(state);

    /// Connected and in the background, and then lost for good.
    Future<void> lost(WidgetTester tester) async {
      phone = FakeForegroundTask();
      final real = FlutterForegroundTaskPlatform.instance;
      FlutterForegroundTaskPlatform.instance = phone;
      addTearDown(() => FlutterForegroundTaskPlatform.instance = real);
      addTearDown(FlutterForegroundTask.resetStatic);
      const location = MethodChannel('flutter.baseflow.com/geolocator');
      messenger.setMockMethodCallHandler(location, (_) async => 0);
      addTearDown(() => messenger.setMockMethodCallHandler(location, null));

      links = LinkService.forTest(client);
      service = BleForegroundService.forTest();
      await service.start(
        client,
        permissions: PermissionCenter(),
        links: links,
      );
      client.up(flipper);
      await tester.pump(const Duration(seconds: 1));
      app(AppLifecycleState.paused);
      client.dropped(flipper);
      await tester.pump(const Duration(seconds: 1));
      client.gone();
      await tester.pump(const Duration(seconds: 1));
      expect(client.waits.single.open, isTrue, reason: 'premise');
      expect(phone.running, isTrue, reason: 'premise');
    }

    /// Lets everything run out, so that no timer is left for the test binding
    /// to complain about.
    Future<void> end(WidgetTester tester) async {
      service.stop();
      links.dispose();
      await tester.pump(const Duration(seconds: 1));
    }

    // The wait itself is left on, for when the user opens the app.
    testWidgets('is half an hour', (tester) async {
      await lost(tester);

      await tester.pump(almost);
      expect(phone.running, isTrue);
      await tester.pump(const Duration(minutes: 1));

      expect(phone.running, isFalse);
      expect(client.waits.single.open, isTrue);
      await end(tester);
    });

    testWidgets('does not count with the app open', (tester) async {
      await lost(tester);
      app(AppLifecycleState.resumed);

      await tester.pump(limit * 2);

      expect(phone.running, isTrue);
      await end(tester);
    });

    testWidgets('starts over when the app was opened', (tester) async {
      await lost(tester);
      await tester.pump(almost);

      app(AppLifecycleState.resumed);
      app(AppLifecycleState.paused);
      await tester.pump(almost);
      expect(phone.running, isTrue);
      await tester.pump(const Duration(minutes: 1));

      expect(phone.running, isFalse);
      await end(tester);
    });

    testWidgets('starts over when the app is opened after it', (tester) async {
      await lost(tester);
      await tester.pump(limit);
      expect(phone.running, isFalse, reason: 'premise');

      app(AppLifecycleState.resumed);
      await tester.pump(const Duration(seconds: 1));
      expect(phone.running, isTrue);
      expect(phone.title, 'Waiting for Flipper…');
      app(AppLifecycleState.paused);
      await tester.pump(almost);
      expect(phone.running, isTrue);
      await tester.pump(const Duration(minutes: 1));

      expect(phone.running, isFalse);
      await end(tester);
    });

    testWidgets('is over with the link back', (tester) async {
      await lost(tester);
      await tester.pump(almost);

      client.up(flipper);
      await tester.pump(limit * 2);
      expect(phone.running, isTrue);
      client.gone();
      await tester.pump(almost);

      expect(phone.running, isTrue, reason: 'half an hour for this loss too');
      await end(tester);
    });

    testWidgets('does not start over with each dial that fails', (
      tester,
    ) async {
      await lost(tester);
      await tester.pump(almost);

      client.dialling(flipper);
      await tester.pump(const Duration(seconds: 5));
      client.gone();
      await tester.pump(const Duration(minutes: 1));

      expect(phone.running, isFalse);
      await end(tester);
    });

    // It would take the link that is being made down with it.
    testWidgets('does not end a dial under way', (tester) async {
      await lost(tester);
      await tester.pump(almost);

      client.dialling(flipper);
      await tester.pump(const Duration(minutes: 2));
      expect(phone.running, isTrue);
      client.up(flipper);
      await tester.pump(const Duration(seconds: 1));

      expect(phone.running, isTrue);
      expect(phone.starts, 1);
      expect(phone.title, 'Connected to b1');
      await end(tester);
    });
  });

  group('the "Connection Lost" notification', () {
    const channel = MethodChannel('dexterous.com/flutter/local_notifications');
    const window = MethodChannel('window_manager');
    late List<MethodCall> calls;
    late ConnectionNotificationService service;

    /// The plugin method that fails, if any. A case sets it after [connected],
    /// which clears it: bringing the link up there already calls `cancel`.
    String? failing;

    /// What reached `guardedFailureSink`, by label.
    late List<String> failures;

    List<Object?> bodies() => [
      for (final call in calls)
        if (call.method == 'show') (call.arguments as Map)['body'],
    ];

    /// In the background with [flipper] connected. Run on the fake clock of
    /// `testWidgets`: the notification waits two seconds of it.
    ///
    /// [permissions] defaults to one that knows nothing, which lets every post
    /// through. [windowFocused], when given, makes it a computer, whose window
    /// has the focus or not. [raise] is what brings that forward.
    Future<void> connected(
      WidgetTester tester, {
      bool isIOS = false,
      Future<void> Function()? raise,
      bool? windowFocused,
      AppLifecycleState app = AppLifecycleState.paused,
      bool before = false,
      PermissionCenter? permissions,
    }) async {
      calls = [];
      failing = null;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == failing) throw PlatformException(code: 'failed');
        return call.method == 'initialize' ? true : null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      failures = [];
      guardedFailureSink = (what, verb, error, stack) => failures.add(what);
      addTearDown(() => guardedFailureSink = null);
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      await NotificationCenter.instance.initialize();

      if (windowFocused != null) {
        messenger.setMockMethodCallHandler(
          window,
          (call) async => call.method == 'isFocused' ? windowFocused : null,
        );
        addTearDown(() => messenger.setMockMethodCallHandler(window, null));
      }

      links = LinkService.forTest(client);
      if (before) client.sessions = [held(flipper)];
      service = ConnectionNotificationService.forTest(
        isIOS: isIOS,
        isDesktop: windowFocused != null,
        raise: raise,
      );
      await service.start(
        client,
        permissions: permissions ?? PermissionCenter(),
        links: links,
      );
      service.didChangeAppLifecycleState(app);
      if (!before) client.up(flipper);
      await tester.pump(const Duration(seconds: 1));
    }

    /// Lets everything run out, so that no timer is left for the test binding
    /// to complain about. Unless a case made the plugin fail, nothing may have
    /// been recorded.
    Future<void> end(WidgetTester tester) async {
      service.stop();
      links.dispose();
      await tester.pump(const Duration(seconds: 1));
      if (failing == null) expect(failures, isEmpty);
    }

    testWidgets('is not sent while the app is getting the link back', (
      tester,
    ) async {
      await connected(tester);

      // Longer than flipperlib leaves between the two, so that each of them
      // has to hold it back.
      client.dropped(flipper);
      await tester.pump(const Duration(seconds: 5));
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

    testWidgets('is sent for a link a widget made after a Disconnect', (
      tester,
    ) async {
      await connected(tester);
      unawaited(
        links.disconnectDevice(flipper, id: 'b1', link: FlipperLink.ble),
      );
      client.gone(reason: 'disconnect requested');
      await tester.pump(const Duration(seconds: 3));
      links.bluetoothAskedFor('b1');
      client.up(flipper);
      await tester.pump(const Duration(seconds: 1));

      client.gone();
      await tester.pump(const Duration(seconds: 3));

      expect(bodies(), hasLength(1));
      await end(tester);
    });

    testWidgets('is sent for a link that was there before the app', (
      tester,
    ) async {
      await connected(tester, before: true);

      client.gone();
      await tester.pump(const Duration(seconds: 3));

      expect(bodies(), hasLength(1));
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

    // On a computer the app stays open, and what the user looks at is the
    // window that has the focus. Windows and Linux post only since #865.
    testWidgets('is not sent on a computer while its window has the focus', (
      tester,
    ) async {
      await connected(
        tester,
        windowFocused: true,
        app: AppLifecycleState.resumed,
      );

      client.gone();
      await tester.pump(const Duration(seconds: 3));

      expect(bodies(), isEmpty);
      await end(tester);
    });

    Future<void> click() => messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(
        const MethodCall('didReceiveNotificationResponse', {
          'notificationResponseType': 0,
        }),
      ),
      (_) {},
    );

    testWidgets('brings the window forward when it is clicked', (tester) async {
      var raised = 0;
      await connected(
        tester,
        windowFocused: false,
        raise: () async => raised++,
      );
      expect(raised, 0);

      await click();

      expect(raised, 1);
      await end(tester);
    });

    // The center has one handler, and where nothing is raised it is push's.
    testWidgets('leaves the click to push where nothing is raised', (
      tester,
    ) async {
      final taps = <String?>[];
      await connected(tester);
      await NotificationCenter.instance.handleTaps(taps.add);
      service.stop();
      await service.start(
        client,
        permissions: PermissionCenter(),
        links: links,
      );

      await click();

      expect(taps, hasLength(1));
      await end(tester);
    });

    testWidgets('is sent on a computer once another window has the focus', (
      tester,
    ) async {
      await connected(
        tester,
        windowFocused: true,
        app: AppLifecycleState.resumed,
      );
      service.onWindowBlur();

      client.gone();
      await tester.pump(const Duration(seconds: 3));

      expect(bodies(), ['Lost connection to b1']);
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

    // The permission check decides, before the plugin is asked; it is not left
    // to the plugin. #442.
    testWidgets('is not sent once the user has turned notifications off', (
      tester,
    ) async {
      await connected(
        tester,
        permissions: PermissionCenter()
          ..record(AppPermission.pushNotifications, PermissionOutcome.denied),
      );

      client.gone();
      await tester.pump(const Duration(seconds: 3));

      expect(bodies(), isEmpty);
      expect(failures, isEmpty);
      await end(tester);
    });

    // Putting the notice away leaves the setting off. `shouldNotice` would
    // take a dismissed notice for a setting that is on.
    testWidgets(
      'is not sent while notifications are off and their notice was dismissed',
      (tester) async {
        final permissions = PermissionCenter()
          ..record(AppPermission.pushNotifications, PermissionOutcome.denied);
        await permissions.dismiss(AppPermission.pushNotifications);
        // If the dismissal had not taken, the case would be the one above and
        // no longer tell `isDenied` from `shouldNotice`.
        expect(
          permissions.shouldNotice(AppPermission.pushNotifications),
          isFalse,
        );
        await connected(tester, permissions: permissions);

        client.gone();
        await tester.pump(const Duration(seconds: 3));

        expect(bodies(), isEmpty);
        await end(tester);
      },
    );

    // The setting is read again for each loss and not kept, or a user who
    // turned notifications back on in the system settings would be told
    // nothing.
    testWidgets('is sent once notifications are turned back on', (
      tester,
    ) async {
      final permissions = PermissionCenter()
        ..record(AppPermission.pushNotifications, PermissionOutcome.denied);
      await connected(tester, permissions: permissions);
      client.gone();
      await tester.pump(const Duration(seconds: 3));
      expect(bodies(), isEmpty);

      permissions.record(
        AppPermission.pushNotifications,
        PermissionOutcome.granted,
      );
      client.up(flipper);
      await tester.pump(const Duration(seconds: 1));
      client.gone();
      await tester.pump(const Duration(seconds: 3));

      expect(bodies(), ['Lost connection to b1']);
      await end(tester);
    });

    // A failure the permission check cannot rule out, such as a channel that
    // broke. Unguarded, it reaches the zone and the binding fails the case;
    // caught any way but by `guarded`, it never reaches the sink and the label
    // check fails.
    testWidgets('records a post that fails', (tester) async {
      await connected(tester);
      failing = 'show';

      client.gone();
      await tester.pump(const Duration(seconds: 3));

      // It was the post that failed, and not something before it.
      expect(bodies(), ['Lost connection to b1']);
      expect(failures, [
        '[Notifications] show the connection-lost notification',
      ]);
      await end(tester);
    });

    // The take-down runs from the stream's listener, where nothing waits for
    // it either.
    testWidgets('records a take-down that fails', (tester) async {
      await connected(tester);
      client.gone();
      await tester.pump(const Duration(seconds: 3));
      failing = 'cancel';

      client.up(flipper);
      await tester.pump(const Duration(seconds: 1));

      expect(calls.last.method, 'cancel');
      expect(failures, [
        '[Notifications] cancel the connection-lost notification',
      ]);
      await end(tester);
    });
  });
}
