import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/app/linux_window_size.dart';
import 'package:qunleashed/services/logging.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:window_manager/window_manager.dart';

import 'kept_lines.dart';

/// A store that counts the writes reaching it, and refuses them when told to:
/// what `setMockInitialValues` cannot show, since a value written twice reads
/// back the same as one written once. Through the platform interface, the way
/// `refusing_prefs.dart` does it.
class _CountingStore extends InMemorySharedPreferencesStore {
  _CountingStore(super.data, {required this.refuse}) : super.withData();

  final bool refuse;
  int writes = 0;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    writes++;
    return refuse ? false : super.setValue(valueType, key, value);
  }
}

/// The Linux window's size, kept between runs.
///
/// Driven through the real `window_manager` channel in both directions, the
/// way `app_shutdown_test.dart` drives it: the calls the plugin would carry
/// out are recorded, and the events arrive the way the plugin sends them.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('window_manager');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const settle = Duration(milliseconds: 500);

  /// What the plugin was asked to do, in order.
  late List<String> calls;

  /// The window as the plugin would report it.
  late Size size;
  late bool maximized;

  setUp(() {
    calls = [];
    size = const Size(1280, 720);
    maximized = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments is Map ? call.arguments as Map : const {};
      switch (call.method) {
        case 'setBounds':
          calls.add('setSize ${args['width']}x${args['height']}');
        case 'getBounds':
          calls.add('getSize');
          return {
            'x': 0.0,
            'y': 0.0,
            'width': size.width,
            'height': size.height,
          };
        case 'isMaximized':
          calls.add('isMaximized');
          return maximized;
        default:
          calls.add(call.method);
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  });

  void keptBefore(Object? value) => SharedPreferences.setMockInitialValues({
    LinuxWindowSize.prefsKey: ?value,
  });

  Future<Object?> keptNow() async =>
      (await SharedPreferences.getInstance()).get(LinuxWindowSize.prefsKey);

  _CountingStore countingWrites({String? kept, bool refuse = false}) {
    final store = _CountingStore({
      // The legacy API reads only keys under this prefix.
      'flutter.${LinuxWindowSize.prefsKey}': ?kept,
    }, refuse: refuse);
    SharedPreferencesStorePlatform.instance = store;
    SharedPreferences.resetStatic();
    addTearDown(() {
      SharedPreferences.setMockInitialValues(const {});
      SharedPreferences.resetStatic();
    });
    return store;
  }

  LinuxWindowSize installed() {
    final memory = LinuxWindowSize(settle: settle);
    memory.install();
    // windowManager keeps a process-wide ObserverList, so a listener left
    // behind here hears the events of every case after it.
    addTearDown(() => windowManager.removeListener(memory));
    return memory;
  }

  /// An event, delivered the way the platform delivers it.
  Future<void> window(String event) => messenger.handlePlatformMessage(
    'window_manager',
    const StandardMethodCodec().encodeMethodCall(
      MethodCall('onEvent', {'eventName': event}),
    ),
    (_) {},
  );

  group('restore', () {
    test('puts the size back, then maximizes', () async {
      keptBefore('1000x700 maximized');
      await LinuxWindowSize().restore();
      // The size first: it is the one unmaximizing gives back.
      expect(calls, ['ensureInitialized', 'setSize 1000.0x700.0', 'maximize']);
    });

    test('a size alone is not maximized', () async {
      keptBefore('1000x700');
      await LinuxWindowSize().restore();
      expect(calls, ['ensureInitialized', 'setSize 1000.0x700.0']);
    });

    test('maximized alone sets no size', () async {
      keptBefore('maximized');
      await LinuxWindowSize().restore();
      expect(calls, ['ensureInitialized', 'maximize']);
    });

    test('nothing kept leaves the window as the runner made it', () async {
      keptBefore(null);
      await LinuxWindowSize().restore();
      expect(calls, isEmpty);
    });

    test('a size at the smallest edge is put back', () async {
      keptBefore('100x100');
      await LinuxWindowSize().restore();
      expect(calls, ['ensureInitialized', 'setSize 100.0x100.0']);
    });

    for (final raw in <Object>[
      '50x50',
      '1000x50',
      '50x1000',
      '99x700',
      '10000x700',
      '700x10000',
      '99999999999999999999x700',
      'abc',
      '',
      '1000 x 700',
      '1000x',
      '1000x700 maximized extra',
      'maximized 1000x700',
      '123456x700',
      1000,
    ]) {
      test(
        '${raw is String ? '"$raw"' : '$raw'} is not a size to put back',
        () async {
          keptBefore(raw);
          await LinuxWindowSize().restore();
          expect(calls, isEmpty);
        },
      );
    }

    // Kept for reading later and not alerted on: one launch at the default
    // size costs the user nothing they cannot drag back.
    test('a kept size it cannot read is reported, as caught', () async {
      recordKeptLines();
      keptBefore('1000 x 700');
      await LinuxWindowSize().restore();
      final lines = keptAbout('[Window] ignored a kept size');
      expect(lines, isNotEmpty);
      expect(lines.first, contains('"1000 x 700"'));
      expect(keptLevelOf(lines.first), KeptLevel.caught);
    });
  });

  group('keeping', () {
    testWidgets('a drag is kept once, where it stops', (tester) async {
      keptBefore(null);
      installed();

      // Longer than the settle, so a wait that started at the first step
      // and did not start over would have ended mid-drag.
      for (var width = 900.0; width <= 1000; width += 25) {
        size = Size(width, 600);
        await window('resize');
        await tester.pump(const Duration(milliseconds: 150));
        expect(calls, isEmpty, reason: 'still moving at $width');
      }

      await tester.pump(settle);
      expect(calls, ['isMaximized', 'getSize']);
      expect(await keptNow(), '1000x600');
    });

    testWidgets('maximized, it keeps the size it had before', (tester) async {
      keptBefore('1000x700');
      final memory = installed();
      await memory.restore();
      calls.clear();

      maximized = true;
      size = const Size(3840, 2090);
      await window('maximize');
      await tester.pump(settle);

      // Not asked: a maximized window fills the work area.
      expect(calls, ['isMaximized']);
      expect(await keptNow(), '1000x700 maximized');
    });

    testWidgets('unmaximized, it keeps the size it came back to', (
      tester,
    ) async {
      keptBefore('1000x700 maximized');
      final memory = installed();
      await memory.restore();

      // Not quite the size restored: what the window manager gave back is
      // read, rather than the size remembered.
      maximized = false;
      size = const Size(1010, 700);
      await window('unmaximize');
      await tester.pump(settle);

      expect(await keptNow(), '1010x700');
    });

    testWidgets('maximized before any other size, it keeps that alone', (
      tester,
    ) async {
      keptBefore(null);
      installed();

      maximized = true;
      await window('maximize');
      await tester.pump(settle);

      expect(await keptNow(), 'maximized');
    });

    // An event that leaves the size as it was writes nothing: the preferences
    // file is rewritten whole on every write.
    testWidgets('a size it already keeps is not written again', (tester) async {
      final store = countingWrites(kept: '1000x700');
      final memory = installed();
      await memory.restore();

      size = const Size(1000, 700);
      await window('resize');
      await tester.pump(settle);
      expect(store.writes, 0, reason: 'the size the last run kept');

      size = const Size(1100, 700);
      await window('resize');
      await tester.pump(settle);
      await window('resize');
      await tester.pump(settle);
      expect(store.writes, 1, reason: 'one change, kept once');
    });

    // Dragged down to its title bar: the next run would refuse it, so the
    // size before it stays kept.
    testWidgets('a size the next run would refuse is not kept', (tester) async {
      keptBefore('1000x700');
      final memory = installed();
      await memory.restore();

      size = const Size(1000, 60);
      await window('resize');
      await tester.pump(settle);
      expect(await keptNow(), '1000x700');

      maximized = true;
      await window('maximize');
      await tester.pump(settle);
      expect(await keptNow(), '1000x700 maximized');
    });

    testWidgets('a write the store refused is tried again', (tester) async {
      final store = countingWrites(refuse: true);
      installed();

      size = const Size(1000, 700);
      await window('resize');
      await tester.pump(settle);
      await window('resize');
      await tester.pump(settle);

      expect(store.writes, 2);
    });

    testWidgets('keep does not wait for the window to settle', (tester) async {
      keptBefore(null);
      final memory = installed();

      size = const Size(1100, 800);
      await window('resize');
      await memory.keep();
      expect(await keptNow(), '1100x800');

      // And the one that was waiting is gone, not kept a second time.
      await tester.pump(settle);
      expect(calls, ['isMaximized', 'getSize']);
    });
  });

  // `_runApp` is where it comes together, and pumping it is not on offer, so
  // this reads the source, the way `rail_settings_test.dart` checks the side
  // bar's read. A weak test; stronger than the nothing it replaces.
  test('main() puts it back before the app is up, and keeps it to the end', () {
    // `_runApp`'s own body: the setup window has a `runApp` of its own
    // further up the file.
    final whole = File('lib/main.dart').readAsStringSync();
    final start = whole.indexOf('Future<void> _runApp(');
    expect(start, isNonNegative, reason: '_runApp has moved');
    final source = whole.substring(start);
    final run = source.indexOf(RegExp(r'(?<![\w])runApp\('));
    expect(run, isNonNegative);

    // Unguarded, a store or channel that throws takes `_runApp` down before
    // the window is ever shown; unbounded, one that never answers does.
    final restore = RegExp(
      r"guarded\(\s*'\[Window\][^']*',\s*\(\) => windowSize\.restore\(\)"
      r'\.timeout\(',
    ).firstMatch(source);
    expect(
      restore,
      isNotNull,
      reason: 'the restore is no longer guarded and bounded',
    );
    expect(
      restore!.start,
      lessThan(run),
      reason: 'the first frame is drawn before the size is put back',
    );
    expect(source, contains('windowSize.install();'));
    expect(
      source,
      contains('keepWindowSize: windowSize?.keep'),
      reason: 'a resize just before quitting is lost with the process',
    );
  });
}
