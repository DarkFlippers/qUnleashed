import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/theme/snow/settings.dart';
import 'package:qunleashed/theme/snow/snowfall.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Snow over the app in the holiday season: when it falls, that it never
/// takes a touch or the user's place in the app, and that it stops costing
/// anything once it is not on screen.
///
/// No `pumpAndSettle` anywhere below while snow is falling: the snow never
/// stops, so a frame is always due and the call would time out.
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
    Widget home = const Text('home'),
  }) => MaterialApp(
    theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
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
      // The 1st to the 14th of the other months, so a check that read the
      // day and forgot the month would fail here.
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

  testWidgets('it moves, and asks for nothing once it is off', (tester) async {
    await tester.pumpWidget(app());
    final paint = tester.renderObject(
      find.descendant(of: layer, matching: find.byType(CustomPaint)),
    );
    expect(paint.debugNeedsPaint, isFalse);

    // Time passes with no frame drawn: the flakes are due to move.
    await tester.binding.delayed(const Duration(milliseconds: 40));
    expect(paint.debugNeedsPaint, isTrue);
    await tester.pump();

    await settings.setEnabled(false);
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.binding.delayed(const Duration(seconds: 1));
    expect(
      tester.binding.hasScheduledFrame,
      isFalse,
      reason: 'a timer left running would still be asking for frames',
    );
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
