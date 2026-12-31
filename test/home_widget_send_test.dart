import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/home_widget/service.dart';

import 'fake_app_client.dart';
import 'kept_lines.dart';

const _channel = MethodChannel('qunleashed/home_widget');

/// Whether [state] is how a send ends, before the key's name comes back.
bool _isLast(String state) => state == 'sent' || state.startsWith('error');

/// A tap on a widget, from the message Android sends to what the Flipper is
/// asked and what the widget then shows.
void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final service = HomeWidgetService.instance;
  late FakeAppClient client;
  late List<String> states;

  setUp(() {
    recordKeptLines();
    states = [];
    messenger.setMockMethodCallHandler(_channel, (call) async {
      if (call.method == 'state') {
        states.add((call.arguments as Map)['state'] as String);
      }
      return null;
    });
    client = FakeAppClient();
    service.debugSupported = true;
    service.install(client: client, promote: () async {});
    addTearDown(() {
      service.debugSupported = null;
      messenger.setMockMethodCallHandler(_channel, null);
      return client.close();
    });
  });

  Future<void> tap(Map<String, Object> key) async {
    await messenger.handlePlatformMessage(
      _channel.name,
      _channel.codec.encodeMethodCall(
        MethodCall('send', {'widgetId': 7, ...key}),
      ),
      null,
    );
    // The hold between a press and its release is half a second.
    for (var i = 0; i < 100 && !states.any(_isLast); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  Map<String, Object> remote({String? button, int? index}) => {
    'name': 'TV',
    'category': 'infrared',
    'remotePath': '/ext/infrared/TV.ir',
    'holdToSend': false,
    'buttonName': ?button,
    'buttonIndex': ?index,
  };

  test('sends the button of a remote once, by its name', () async {
    await tap(remote(button: 'Power'));

    expect(client.calls, [
      'appStart(Infrared, RPC)',
      'appLoadFile(/ext/infrared/TV.ir)',
      'appButtonPressRelease(Power, 0)',
      'appExit',
    ]);
    expect(states, ['connecting', 'sending', 'sent']);
  });

  test('sends a button its name would not find by its place', () async {
    await tap(remote(button: 'Power', index: 4));

    // With a name given too, the firmware would go by the name.
    expect(client.calls, contains('appButtonPressRelease(, 4)'));
  });

  test('says a button the Flipper refused was not sent', () async {
    client.pressThrows = StateError('refused');
    await tap(remote(button: 'Gone'));

    expect(states.last, 'errorFailed');
    expect(client.calls.last, 'appExit');
    expect(keptAbout('[HomeWidget]'), hasLength(1));
  });

  test('asks the Flipper nothing for a remote with no button', () async {
    await tap(remote());

    expect(states, ['errorFile']);
    expect(client.calls, isEmpty);
  });

  // As stored before widgets could hold a button, and what a file with a
  // decoded protocol is stored as now.
  test('presses and releases a Sub-GHz file', () async {
    await tap({
      'name': 'garage',
      'category': 'subghz',
      'remotePath': '/ext/subghz/garage.sub',
      'holdToSend': true,
    });

    expect(client.calls, [
      'appStart(Sub-GHz, RPC)',
      'appLoadFile(/ext/subghz/garage.sub)',
      'appButtonPress',
      'appButtonRelease',
      'appExit',
    ]);
    expect(states, ['connecting', 'sending', 'sent']);
  });
}
