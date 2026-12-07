import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/app/linux_window_size.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:window_manager/window_manager.dart';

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
      // The size first: it is the one unmaximizing gives back, and set after
      // the maximize it would be the maximized window's.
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

    for (final raw in <Object>[
      '50x50',
      '1000x50',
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
  });

  group('keeping', () {
    testWidgets('a drag is kept once, where it stops', (tester) async {
      keptBefore(null);
      installed();

      for (final width in [900.0, 950.0, 1000.0]) {
        size = Size(width, 600);
        await window('resize');
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(calls, isEmpty, reason: 'still moving');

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

      // Not asked: a maximized window's size is the screen's.
      expect(calls, ['isMaximized']);
      expect(await keptNow(), '1000x700 maximized');
    });

    testWidgets('unmaximized, it keeps the size it came back to', (
      tester,
    ) async {
      keptBefore('1000x700 maximized');
      final memory = installed();
      await memory.restore();

      maximized = false;
      size = const Size(1000, 700);
      await window('unmaximize');
      await tester.pump(settle);

      expect(await keptNow(), '1000x700');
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
}
