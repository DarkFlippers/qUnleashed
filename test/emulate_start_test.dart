import 'package:flipperlib/flipperlib.dart' hide DateTime;
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/emulate/service.dart';

import 'fake_app_client.dart';

/// Opening a key on the Flipper, and every way that goes wrong.
///
/// This is the half of `EmulateService` that `emulate_service_test.dart` said
/// it could not reach: `start` binds the session first, and
/// `FlipperSessionBinding`'s only constructor was private to flipperlib, so a
/// fake client could not return one. `FlipperSessionBinding.unbound()` is what
/// opened it — dart-flipperlib#5.
///
/// What is still not covered is the reason the binding exists: an emulation
/// belongs to the Flipper it started on, and `_onConnection` closes it when
/// another takes its place. That needs a *live* session, which `unbound` is
/// by definition not.
void main() {
  late FakeAppClient client;
  late EmulateService service;

  setUp(() {
    client = FakeAppClient();
    service = EmulateService(client: client);
  });
  tearDown(() => client.close());

  group('a run that works', () {
    test('starts the app and loads the file, in that order', () async {
      final result = await service.start(key());

      expect(result.isOk, isTrue);
      expect(client.calls, [
        'appStart(Sub-GHz, RPC)',
        'appLoadFile(/ext/subghz/garage.sub)',
      ]);
    });

    test('is running, and remembers what on', () async {
      await service.start(key());

      expect(service.isRunning, isTrue);
      expect(service.activeKey?.name, 'garage');
      await pumpEventQueue();
      expect(client.connectionWatched, isTrue, reason: 'until it stops');
    });

    // The app is started with `RPC` as its argument, not the file: the file
    // arrives separately through appLoadFile, and an app handed a path as an
    // argument opens it without the app ever entering RPC mode.
    test('starts the app in RPC mode rather than with the file', () async {
      await service.start(key());

      expect(client.calls.first, contains('RPC'));
      expect(client.calls.first, isNot(contains('/ext/')));
    });
  });

  group('a request before the file', () {
    test('goes between the app opening and the file loading', () async {
      final result = await service.start(
        key(),
        beforeLoad: () async => client.calls.add('before load'),
      );

      expect(result.isOk, isTrue);
      expect(client.calls, [
        'appStart(Sub-GHz, RPC)',
        'before load',
        'appLoadFile(/ext/subghz/garage.sub)',
      ]);
    });

    test('that throws fails the start and closes the app', () async {
      final result = await service.start(
        key(),
        beforeLoad: () async => throw StateError('link went'),
      );

      expect(result.error, EmulateError.appStartFailed);
      expect(service.isRunning, isFalse);
      expect(client.calls, ['appStart(Sub-GHz, RPC)', 'appExit']);
    });
  });

  group('an app opened with no file', () {
    test('is started in RPC mode, loads nothing, and closes on stop', () async {
      final result = await service.open('NFC');

      expect(result.isOk, isTrue);
      expect(service.isRunning, isTrue);
      expect(service.activeKey, isNull);
      await service.stop();
      expect(client.calls, ['appStart(NFC, RPC)', 'appExit']);
    });

    test('is not open when the Flipper is busy', () async {
      client.startThrows = rpcFailure(FlipperRpcAppSystemLockedException.new);

      final result = await service.open('NFC');

      expect(result.error, EmulateError.busy);
      expect(service.isRunning, isFalse);
      await pumpEventQueue();
      expect(client.connectionWatched, isFalse, reason: 'no stop is coming');
    });
  });

  // A stop with nothing open finishes at once, inside the call that stores
  // it: stored anyway, it answered every later stop without closing anything.
  test('a start forgets the exit the last stop confirmed', () async {
    await service.start(key());
    await service.stop();
    expect(service.exitConfirmed, isTrue);

    await service.start(key());

    expect(service.exitConfirmed, isFalse);
  });

  test('a stop with nothing open leaves the next one working', () async {
    await service.stop();
    await service.start(key());

    await service.stop();

    expect(client.calls.last, 'appExit');
    expect(service.isRunning, isFalse);
  });

  group('the app refusing to start', () {
    test('reads a locked system as busy, not as a failure', () async {
      client.startThrows = rpcFailure(FlipperRpcAppSystemLockedException.new);

      final result = await service.start(key());

      expect(result.error, EmulateError.busy);
    });

    test('reads a busy device as busy', () async {
      client.startThrows = rpcFailure(FlipperRpcBusyException.new);

      final result = await service.start(key());

      expect(result.error, EmulateError.busy);
    });

    // Busy is a "try again"; anything else is not, and the two show the user
    // different things.
    test('reads anything else as a failed start', () async {
      client.startThrows = StateError('transport is gone');

      final result = await service.start(key());

      expect(result.error, EmulateError.appStartFailed);
    });

    test('never reaches the file', () async {
      client.startThrows = StateError('transport is gone');

      await service.start(key());

      expect(client.calls, ['appStart(Sub-GHz, RPC)']);
      expect(service.isRunning, isFalse);
    });
  });

  group('the file refusing to load', () {
    setUp(() => client.loadThrows = StateError('no such file'));

    test('is its own answer, not a failed start', () async {
      final result = await service.start(key());

      expect(result.error, EmulateError.loadFileFailed);
    });

    // The app is already up at this point. Leaving it there would strand a
    // scene on the Flipper with nothing driving it.
    test('closes the app it had already started', () async {
      await service.start(key());

      expect(client.calls, contains('appExit'));
      expect(service.isRunning, isFalse);
      expect(service.activeKey, isNull);
    });
  });

  // The real device does not always send APP_STARTED, so the call waits and
  // then goes on anyway. Without the fallback the load would never be tried.
  test('loads the file even when the app never says it started', () async {
    client.reportsStarted = false;

    final result = await service
        .start(key())
        .timeout(const Duration(seconds: 30));

    expect(result.isOk, isTrue);
    expect(client.calls, contains('appLoadFile(/ext/subghz/garage.sub)'));
  });

  group('an app closed on the Flipper', () {
    test('ends the run, once, and a stop then has nothing to close', () async {
      var closed = 0;
      await service.start(key(), onClosed: () => closed++);

      client.closeApp();
      await pumpEventQueue();
      client.closeApp();
      await pumpEventQueue();

      expect(closed, 1);
      expect(service.isRunning, isFalse);
      expect(service.activeKey, isNull);
      expect(client.connectionWatched, isFalse, reason: 'let go');
      client.calls.clear();
      await service.stop();
      expect(client.calls, isEmpty);
    });

    test('by its own stop is not one', () async {
      var closed = 0;
      await service.start(key(), onClosed: () => closed++);

      await service.stop();
      await pumpEventQueue();

      expect(closed, 0);
      expect(client.notificationsWatched, isFalse, reason: 'let go');
    });

    test('with a key held, leaves none held for the next run', () async {
      await service.start(key());
      expect(await service.sendPress(), isTrue);

      client.closeApp();
      await pumpEventQueue();
      await service.start(key());
      client.calls.clear();

      expect(await service.sendPress(), isTrue);
      expect(client.calls, ['appButtonPress']);
    });

    test('ends one opened with no file too', () async {
      await service.open('NFC');

      client.closeApp();
      await pumpEventQueue();

      expect(service.isRunning, isFalse);
    });

    test('before it ever started is no one\'s', () async {
      client.loadThrows = StateError('no such file');
      var closed = 0;
      await service.start(key(), onClosed: () => closed++);

      client.closeApp();
      await pumpEventQueue();

      expect(closed, 0);
    });
  });

  test('a second start closes the first', () async {
    await service.start(key());
    client.calls.clear();

    await service.start(key());

    expect(
      client.calls.first,
      'appExit',
      reason: 'the run still open belongs to the Flipper it started on',
    );
  });
}
