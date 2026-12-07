import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/app/app.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/services/permissions/center.dart';
import 'package:qunleashed/services/telemetry/settings.dart';
import 'package:qunleashed/theme/snow/scope.dart';
import 'package:qunleashed/theme/snow/settings.dart';
import 'package:qunleashed/theme/snow/snowfall.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'firmware_fixture.dart';

/// Snow over the app in the holiday season: when it falls, that it is drawn
/// over the screen and never takes a touch or the user's place in the app,
/// and that it stops costing anything once it is not on screen.
///
/// **A timer that outlives the snow layer fails every widget test here that
/// mounts the layer**, not any one assertion: flutter_test checks for pending
/// timers once the tree is
/// torn down, and a tick after the layer is gone writes to a disposed
/// notifier. That is what holds the layer to cancelling its timer when it
/// goes.
void main() {
  final december = DateTime(2026, 12, 24, 18);
  final layer = find.byKey(Snowfall.layerKey);

  late SnowSettings settings;

  setUp(() {
    SharedPreferences.setMockInitialValues(const {});
    settings = SnowSettings();
  });

  tearDown(() => settings.dispose());

  /// The app's own arrangement: the overlay in `MaterialApp.builder`, around
  /// the Navigator.
  Widget app({
    DateTime? date,
    bool reduceMotion = false,
    Brightness brightness = Brightness.dark,
    Widget home = const Text('home'),
  }) => MaterialApp(
    theme: buildAppTheme(brightness, const Color(0xFFCC241D)),
    // The app's own setting. With the default, the first frame after a
    // change of theme still has the old theme's colours.
    themeAnimationDuration: Duration.zero,
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
      child: Snowfall(
        settings: settings,
        now: () => date ?? december,
        child: child!,
      ),
    ),
    home: home,
  );

  group('the season', () {
    test('starts on December 1', () {
      expect(isSnowSeason(DateTime(2026, 11, 30, 23, 59)), isFalse);
      expect(isSnowSeason(DateTime(2026, 12, 1)), isTrue);
    });

    test('runs over the new year', () {
      expect(isSnowSeason(DateTime(2026, 12, 31, 23, 59)), isTrue);
      expect(isSnowSeason(DateTime(2027, 1, 1)), isTrue);
      expect(isSnowSeason(DateTime(2027, 1, 7)), isTrue);
    });

    test('ends after January 14', () {
      expect(isSnowSeason(DateTime(2027, 1, 14, 23, 59)), isTrue);
      expect(isSnowSeason(DateTime(2027, 1, 15)), isFalse);
    });

    test('is not the rest of the year', () {
      // A day inside January's part of the season, in every other month,
      // so a check that read the day and forgot the month would fail here.
      for (var month = 2; month <= 11; month++) {
        expect(
          isSnowSeason(DateTime(2027, month, 5)),
          isFalse,
          reason: '$month',
        );
      }
    });
  });

  testWidgets('snow falls in the season', (tester) async {
    await tester.pumpWidget(app());
    expect(layer, findsOneWidget);
  });

  testWidgets('and not outside it', (tester) async {
    await tester.pumpWidget(app(date: DateTime(2026, 7, 1)));
    expect(layer, findsNothing);
    expect(find.text('home'), findsOneWidget);
  });

  testWidgets('or when the system asks for less motion', (tester) async {
    await tester.pumpWidget(app(reduceMotion: true));
    expect(layer, findsNothing);
  });

  testWidgets('the switch takes it away and brings it back', (tester) async {
    await tester.pumpWidget(app());
    expect(layer, findsOneWidget);

    await settings.setEnabled(false);
    await tester.pump();
    expect(layer, findsNothing);

    await settings.setEnabled(true);
    await tester.pump();
    expect(layer, findsOneWidget);
  });

  testWidgets('flipping the switch keeps the state of what is under it', (
    tester,
  ) async {
    // A child with no GlobalKey, which is the case that matters. The
    // Navigator would not do: its key carries its state to a new parent, so
    // an overlay that re-parented it on every flip would pass with it.
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
        home: Snowfall(
          settings: settings,
          now: () => december,
          child: const _Keeper(),
        ),
      ),
    );
    final before = tester.state(find.byType(_Keeper));

    await settings.setEnabled(false);
    await tester.pump();
    expect(layer, findsNothing);
    expect(tester.state(find.byType(_Keeper)), same(before));

    await settings.setEnabled(true);
    await tester.pump();
    expect(layer, findsOneWidget);
    expect(tester.state(find.byType(_Keeper)), same(before));
  });

  testWidgets('a tap goes through the snow to the screen', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      app(
        home: Center(
          child: TextButton(onPressed: () => taps++, child: const Text('tap')),
        ),
      ),
    );
    expect(layer, findsOneWidget);

    await tester.tap(find.text('tap'));
    await tester.pump();
    expect(taps, 1);
  });

  /// Every flake the overlay paints, in order, read off its `Stack` - so
  /// what is under the snow is painted first, and a flake drawn underneath
  /// an opaque screen would come before it.
  List<({Offset at, double radius, Color color})> flakes(WidgetTester tester) {
    final circles = <({Offset at, double radius, Color color})>[];
    final stack = tester.renderObject(
      find.descendant(of: find.byType(Snowfall), matching: find.byType(Stack)),
    );
    expect(
      stack,
      paints..everything((method, args) {
        if (method == #drawCircle) {
          circles.add((
            at: args[0] as Offset,
            radius: args[1] as double,
            color: (args[2] as Paint).color,
          ));
        }
        return true;
      }),
    );
    return circles;
  }

  testWidgets('flakes are drawn over the screen, and move', (tester) async {
    const screen = Color(0xFF123456);
    await tester.pumpWidget(app(home: const ColoredBox(color: screen)));
    final stack = tester.renderObject(
      find.descendant(of: find.byType(Snowfall), matching: find.byType(Stack)),
    );
    var screenAt = -1;
    var firstFlakeAt = -1;
    var call = 0;
    expect(
      stack,
      paints..everything((method, args) {
        if (method == #drawRect &&
            (args[1] as Paint).color.toARGB32() == screen.toARGB32()) {
          if (screenAt < 0) screenAt = call;
        }
        if (method == #drawCircle && firstFlakeAt < 0) firstFlakeAt = call;
        call++;
        return true;
      }),
    );
    expect(screenAt, isNonNegative, reason: 'the screen was painted');
    expect(
      firstFlakeAt,
      greaterThan(screenAt),
      reason: 'the snow is painted after the screen, so over it',
    );

    final size = tester.getSize(find.byType(Snowfall));
    final before = flakes(tester);
    expect(before.length, greaterThanOrEqualTo(24));
    for (final flake in before) {
      expect(flake.at.dx, inInclusiveRange(0, size.width));
      expect(
        flake.at.dy,
        inInclusiveRange(-flake.radius, size.height + flake.radius),
      );
    }

    await tester.binding.delayed(const Duration(seconds: 2));
    await tester.pump();
    final after = flakes(tester);
    expect(after.length, before.length);
    var moved = 0;
    for (var i = 0; i < before.length; i++) {
      if (before[i].at != after[i].at) moved++;
    }
    expect(moved, before.length, reason: 'every flake falls');
  });

  testWidgets('flakes stand out from the background in both themes', (
    tester,
  ) async {
    for (final brightness in Brightness.values) {
      await tester.pumpWidget(app(brightness: brightness));
      final background = buildAppTheme(
        brightness,
        const Color(0xFFCC241D),
      ).extension<QAppColors>()!.background.computeLuminance();
      final drawn = flakes(tester);
      expect(drawn, isNotEmpty, reason: '$brightness: no snow to compare');
      for (final flake in drawn) {
        final opaque = flake.color.withValues(alpha: 1).computeLuminance();
        expect(
          (opaque - background).abs(),
          greaterThan(0.3),
          reason: '$brightness: ${flake.color} on the background',
        );
      }
    }
  });

  testWidgets('an app off the screen stops the snow, and gets it back', (
    tester,
  ) async {
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(app());
    final paint = tester.renderObject(
      find.descendant(of: layer, matching: find.byType(CustomPaint)),
    );

    /// Whether the timer moved the flakes in the time given. Read off the
    /// paint flag rather than a frame: a hidden app draws no frames, so
    /// "nothing was drawn" would be true whether or not the timer ran.
    Future<bool> moves() async {
      await tester.pump();
      expect(paint.debugNeedsPaint, isFalse);
      await tester.binding.delayed(const Duration(milliseconds: 100));
      return paint.debugNeedsPaint;
    }

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(await moves(), isTrue, reason: 'inactive is still on screen');

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    expect(await moves(), isFalse, reason: 'the timer runs in the background');

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    expect(await moves(), isFalse);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(await moves(), isTrue);
    expect(layer, findsOneWidget);
  });

  group('the app', () {
    setUp(resetFirmwareState);

    /// The caller ends with [closeDevice], for the reason
    /// `permission_gate_test.dart`'s `pumpApp` gives: the binding checks for
    /// live timers before any `tearDown` runs.
    Future<DeviceController> pumpApp(
      WidgetTester tester, {
      SnowSettings? snow,
    }) async {
      final (device, client) = mountedDevice();
      await tester.pumpWidget(
        QUnleashedApp(
          client: client,
          diagnostics: DiagnosticsSettings(),
          permissions: PermissionCenter(),
          device: device,
          snow: snow,
        ),
      );
      await tester.pump();
      return device;
    }

    // Whether snow is falling depends on today's date here - `_withSnow`
    // gives the overlay the real clock - so these look for the overlay and
    // the scope, never for the layer.
    testWidgets('puts the snow around every route, and the switch in reach', (
      tester,
    ) async {
      final device = await pumpApp(tester, snow: settings);

      expect(
        find.ancestor(
          of: find.byType(Navigator).first,
          matching: find.byType(Snowfall),
        ),
        findsOneWidget,
      );
      final page = tester.element(find.byType(Scaffold).first);
      expect(SnowScope.maybeOf(page), same(settings));
      await closeDevice(tester, device);
    });

    testWidgets('has none of it when it is handed no settings', (tester) async {
      final device = await pumpApp(tester);

      expect(find.byType(Snowfall), findsNothing);
      final page = tester.element(find.byType(Scaffold).first);
      expect(SnowScope.maybeOf(page), isNull);
      await closeDevice(tester, device);
    });
  });

  testWidgets('coming back reads the date again', (tester) async {
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    var today = DateTime(2026, 11, 30, 23);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
        builder: (context, child) =>
            Snowfall(settings: settings, now: () => today, child: child!),
        home: const Text('home'),
      ),
    );
    expect(layer, findsNothing);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    today = DateTime(2026, 12, 1, 8);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(layer, findsOneWidget);
  });
}

/// Something with a `State` of its own and no key.
class _Keeper extends StatefulWidget {
  const _Keeper();

  @override
  State<_Keeper> createState() => _KeeperState();
}

class _KeeperState extends State<_Keeper> {
  @override
  Widget build(BuildContext context) => const Text('under the snow');
}
