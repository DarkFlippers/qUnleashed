import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/connection/device_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'kept_lines.dart';

import 'unopenable_prefs.dart';

/// The third store with the memoised `load()` — see
/// `settings_store_loads_test.dart` for the shape and the other two.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(recordKeptLines);

  final settings = DeviceSettings.instance;

  // A non-default value for every key, so a test can tell "this came from
  // disk" from "this is the initialiser".
  const stored = <String, Object>{
    'device.autoconnect.usb': false,
    'device.autoconnect.ble': false,
    'device.sync_time_on_start': false,
    'device.internal_storage': true,
    'device.legacy_internal': true,
  };

  Map<String, Object?> snapshot() => {
    'usb': settings.autoConnectUsb,
    'ble': settings.autoConnectBle,
    'sync': settings.syncTimeOnStart,
    'internal': settings.internalStorage,
    'legacy': settings.legacyInternal,
  };

  late Map<String, Object?> defaults;

  setUp(() {
    clearKeptLines();
    SharedPreferences.setMockInitialValues(const {});
    settings.reset();
    defaults = snapshot();
  });

  test('everything stored comes back', () async {
    SharedPreferences.setMockInitialValues(stored);

    await settings.load();

    expect(settings.autoConnectUsb, isFalse);
    expect(settings.autoConnectBle, isFalse);
    expect(settings.syncTimeOnStart, isFalse);
    expect(settings.internalStorage, isTrue);
    expect(settings.legacyInternal, isTrue);
    expect(keptLines, isEmpty, reason: 'a clean read says nothing');
  });

  test('nothing stored is the documented default, not an error', () async {
    await settings.load();

    expect(snapshot(), defaults);
    expect(keptLines, isEmpty);
  });

  // The only case that states the values. Everything else here compares
  // `snapshot()` to `reset()`'s own snapshot, which is a tautology, and the
  // wrong-typed cases below catch a flipped default only as a side effect of
  // `stored` being the exact negation - edit `stored` and that guard goes
  // without a word. No `load()`: `setUp` has already called `reset()`, and
  // loading an empty store is what the case above covers.
  test('the defaults are USB on, BLE on, clock pushed, internal off', () {
    expect(snapshot(), {
      'usb': true,
      'ble': true,
      'sync': true,
      'internal': false,
      'legacy': false,
    });
  });

  test('a load notifies', () async {
    SharedPreferences.setMockInitialValues(stored);
    var notifications = 0;
    void count() => notifications++;
    settings.addListener(count);
    addTearDown(() => settings.removeListener(count));

    await settings.load();

    expect(notifications, 1);
    expect(settings.autoConnectUsb, isFalse);
  });

  // One case per key, so the assertion does not depend on which order _load
  // happens to read in.
  for (final bad in stored.keys) {
    final reverted = switch (bad) {
      'device.autoconnect.usb' => 'usb',
      'device.autoconnect.ble' => 'ble',
      'device.sync_time_on_start' => 'sync',
      'device.internal_storage' => 'internal',
      _ => 'legacy',
    };

    test('a wrong-typed $bad costs that key and nothing else', () async {
      // An int, not a String: that is what pins the `0.0 is T` half of
      // PrefsReader's widening, since without it `99.toDouble() as bool`
      // throws out of the reader and takes the whole store with it.
      SharedPreferences.setMockInitialValues(<String, Object>{
        ...stored,
        bad: 99,
      });

      await settings.load();

      final now = snapshot();
      for (final field in now.keys) {
        expect(
          now[field],
          field == reverted ? defaults[field] : isNot(defaults[field]),
          reason: '$field after a bad $bad',
        );
      }
      expect(settings.loaded, isTrue, reason: 'one key, not the read');
      final kept = keptAbout('[DeviceSettings]');
      expect(kept, hasLength(1));
      expect(kept.single, contains(bad));
    });
  }

  // One entry per load, counted and naming every key in read order. With a
  // single bad key a hard-coded "1" and a .first would both pass.
  test('two wrong-typed keys are one entry that names both', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      ...stored,
      'device.autoconnect.usb': 99,
      'device.sync_time_on_start': 99,
    });

    await settings.load();

    final kept = keptAbout('[DeviceSettings]');
    expect(kept, hasLength(1));
    expect(kept.single, contains('ignored 2'));
    expect(
      kept.single,
      contains('device.autoconnect.usb, device.sync_time_on_start'),
    );
    expect(settings.autoConnectBle, isFalse, reason: 'the third still landed');
  });

  // The behaviour this pins is the difference between auto-connect working on
  // defaults and auto-connect being dead for the process: DeviceController
  // awaits load() *outside* the try that guards its discovery, and load()
  // memoises - so before this store caught its own failure, one bad read was
  // handed to every later caller and _reconcileOnce threw on every firing.
  //
  // Both halves are needed. completes pins the reject-to-resolve flip; the
  // history read pins that the catch is not a bare swallow, which would pass
  // the first half just as well.
  test('a store that will not open leaves the defaults and says so', () async {
    useUnopenablePrefs();
    addTearDown(settings.reset);

    await expectLater(settings.load(), completes);

    expect(snapshot(), defaults, reason: 'auto-connect still runs on these');
    expect(settings.loaded, isFalse);
    final kept = keptAbout('[DeviceSettings] load failed');
    expect(kept, hasLength(1), reason: 'labelled, not an anonymous [uncaught]');
    expect(kept.single, contains('could not be opened'));
    // The entry goes through LogService.describe, so it carries whatever
    // stack the rejection had. Here that is the harness's: `flutter test`
    // runs inside a stack_trace chaining zone that supplies one even for a
    // PlatformException, which in the app arrives bare. What this pins is
    // that describe is called at all - swap it for a plain `$e` and the
    // trace disappears for the errors that do carry one.
    expect(kept.single, contains('\n'));
    expect(settings.loaded, isFalse);
  });

  // #124 guarded the three reads main() makes before runApp, so a store that
  // will not open no longer stops the app - which means this catch is
  // reachable in a running session, and a transient fault should heal on the
  // next read. Bounded: _reconcileOnce awaits load() on a debounce fired by
  // cable events, so it is one round-trip per plug, not a loop.
  test('a failed read is retried by the next caller', () async {
    useUnopenablePrefs();
    addTearDown(settings.reset);

    await settings.load();
    expect(settings.loaded, isFalse);

    SharedPreferences.setMockInitialValues(stored);
    await settings.load();

    expect(settings.autoConnectUsb, isFalse, reason: 'read again');
    expect(settings.loaded, isTrue);
  });

  test('reset puts every field back', () async {
    SharedPreferences.setMockInitialValues(stored);
    await settings.load();
    expect(snapshot(), isNot(defaults));

    settings.reset();

    expect(snapshot(), defaults);
    expect(settings.loaded, isFalse);
  });
}
