import 'package:flipperlib/flipperlib.dart' hide DateTime;
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/archive/category.dart';
import 'package:qunleashed/components/archive/models/key.dart';
import 'package:qunleashed/services/emulate/service.dart';
import 'package:qunleashed/services/logging.dart';

import 'fake_app_client.dart';
import 'kept_lines.dart';

// Unleashed unlshd-091 moved JS Runner from a built-in app to a .fap that the
// loader knows only by its path, so a start by the name `JS Runner` came back
// as an app it does not know (#608).
void main() {
  group('the javascript category', () {
    // The firmware's own path, written out: a typo in the constant would
    // otherwise pass every test that reads it back.
    test('starts JS Runner by the path the firmware opens scripts with', () {
      expect(jsRunnerAppPath, '/ext/apps/assets/js_app.fap');
      expect(ArchiveCategory.javascript.flipperAppName, jsRunnerAppPath);
      expect(_script.appName, jsRunnerAppPath);
    });

    test('knows the name older firmware built it in by', () {
      expect(_script.legacyAppName, 'JS Runner');
    });

    test('still offers to run a script', () {
      expect(ArchiveCategory.javascript.emulatable, isTrue);
      expect(_script.launchMethod, LaunchMethod.app);
    });
  });

  group('running a script', () {
    late FakeAppClient client;
    late EmulateService service;

    setUp(() {
      recordKeptLines();
      client = FakeAppClient();
      service = EmulateService(client: client);
    });
    tearDown(() => client.close());

    test('hands it to JS Runner by its path', () async {
      final result = await service.launchApp(_script);

      expect(result.isOk, isTrue);
      expect(client.calls, [_byPath]);
    });

    // A .fap by its path gets the 15 seconds every other start by path in
    // the app gets; a built-in app by its name keeps 10.
    test('gives the path longer than the name', () async {
      client.startThrowsFor[jsRunnerAppPath] = _unknown();

      await service.launchApp(_script);

      expect(client.startTimeouts, [15, 10]);
    });

    // Firmware before unlshd-091: JS Runner is built in, and there is no
    // .fap at the path.
    test('starts it by name when the path is unknown', () async {
      client.startThrowsFor[jsRunnerAppPath] = _unknown();

      final result = await service.launchApp(_script);

      expect(result.isOk, isTrue);
      expect(client.calls, [_byPath, _byName]);
      // The normal route there, so nothing to look at.
      expect(keptAbout('[Emulate]'), isEmpty);
    });

    // Unleashed unlshd-091 and later without its SD card resources.
    test('says the app is missing when neither is there', () async {
      client
        ..startThrows = _unknown()
        ..statThrows = rpcFailure(FlipperRpcStorageNotExistException.new);

      final result = await service.launchApp(_script);

      expect(result.error, EmulateError.appMissing);
      expect(client.calls, [_byPath, _byName, 'storageStat($jsRunnerAppPath)']);
      // The only record of why the run did not happen; the user was told, so
      // it alerts nobody.
      final line = keptAbout('is not on the SD card');
      expect(line, isNotEmpty);
      expect(line.map(keptLevelOf), everyElement(KeptLevel.caught));
    });

    // Content rather than a count: LogService folds a repeated body.
    test('says both starts failed when the app is there', () async {
      client.startThrows = _unknown();

      final result = await service.launchApp(_script);

      expect(result.error, EmulateError.appStartFailed);
      final line = keptAbout('the start by JS Runner');
      expect(line, isNotEmpty);
      expect(
        line,
        everyElement(
          allOf(
            contains('launchApp failed for javascript .js:'),
            contains('the stat found the app'),
          ),
        ),
      );
    });

    // The loader found JS Runner by name, so the path's refusal says nothing
    // more, and the start by name is the failure - named in its line, which
    // otherwise reads the same as a .fap that failed by its path. A built-in
    // JS Runner always starts once found; a name the loader resolves to a
    // .fap of a menu can fail this way.
    test('reports the start by name when that one finds the app', () async {
      client
        ..startThrowsFor[jsRunnerAppPath] = _unknown()
        ..startThrowsFor['JS Runner'] = FlipperRpcAppCantStartException(
          Main(commandStatus: CommandStatus.ERROR_APP_CANT_START),
        );

      final result = await service.launchApp(_script);

      expect(result.error, EmulateError.appStartFailed);
      expect(client.calls, [_byPath, _byName]);
      final line = keptAbout('ERROR_APP_CANT_START');
      expect(line, isNotEmpty);
      expect(
        line,
        everyElement(
          contains('launchApp failed for javascript .js by JS Runner:'),
        ),
      );
    });

    test('says the Flipper is busy when the start by name does', () async {
      client
        ..startThrowsFor[jsRunnerAppPath] = _unknown()
        ..startThrowsFor['JS Runner'] = rpcFailure(
          FlipperRpcAppSystemLockedException.new,
        );

      final result = await service.launchApp(_script);

      expect(result.error, EmulateError.busy);
      expect(keptAbout('[Emulate]'), isEmpty);
    });

    // Only "unknown" means the firmware might know the app by name: any other
    // answer means the loader found the .fap, or was locked before it looked.
    test('does not try the name after any other failure', () async {
      client.startThrows = rpcFailure(FlipperRpcAppCantStartException.new);

      final result = await service.launchApp(_script);

      expect(result.error, EmulateError.appStartFailed);
      expect(client.calls, [_byPath]);
    });

    test('says the Flipper is busy without trying the name', () async {
      client.startThrows = rpcFailure(FlipperRpcAppSystemLockedException.new);

      final result = await service.launchApp(_script);

      expect(result.error, EmulateError.busy);
      expect(client.calls, [_byPath]);
    });
  });
}

const _path = '/ext/apps/Scripts/blink.js';
const _byPath = 'appStart($jsRunnerAppPath, $_path)';
const _byName = 'appStart(JS Runner, $_path)';

/// What the Flipper answers a start of an app its loader does not know with.
FlipperRpcException _unknown() =>
    rpcFailure(FlipperRpcInvalidParametersException.new);

final _script = ArchiveKey(
  name: 'blink',
  category: ArchiveCategory.javascript,
  state: ArchiveKeyState.synced,
);
