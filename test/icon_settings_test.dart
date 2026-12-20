import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/option/pages/theme.dart';
import 'package:qunleashed/theme/icon/launcher.dart';
import 'package:qunleashed/theme/icon/scope.dart';
import 'package:qunleashed/theme/icon/settings.dart';
import 'package:qunleashed/theme/snow/snowfall.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'kept_lines.dart';
import 'refusing_prefs.dart';
import 'unopenable_prefs.dart';

/// Remembering which launcher icon the app wears and whether the clock
/// decides it, the Theme screen's picker and switch, and the one call site
/// that puts the worn icon on every platform's launcher.
///
/// Not a `static final instance` - `_runApp` builds it (ADR 0002) - so each
/// test builds its own and there is no state to `reset()` between them.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late IconSettings settings;

  setUp(() {
    recordKeptLines();
    SharedPreferences.setMockInitialValues(const {});
    settings = IconSettings();
    addTearDown(settings.dispose);
  });

  test(
    'the default is the season\'s icon, before and after the read',
    () async {
      final expected = IconSettings.defaultIcon(DateTime.now());
      expect(settings.icon, expected, reason: 'before the read');
      await settings.load();
      expect(settings.icon, expected, reason: 'with nothing stored');
      expect(keptLines, isEmpty, reason: 'nothing stored is not a failure');
    },
  );

  test('the season default wears the hat through the winter, and the '
      'shipped icon outside it', () {
    // The icon's winter is wider than snow's - December 1 through the end
    // of February, both ends included - and `isIconSeason` owns the rule.
    // The month test needs no leap-year branch: February ends when it
    // ends, the 28th or the 29th, and these pin that on a common year and
    // a leap one.
    expect(IconSettings.defaultIcon(DateTime(2026, 11, 30)), AppIcon.unleashed);
    expect(IconSettings.defaultIcon(DateTime(2026, 12, 1)), AppIcon.festive);
    expect(
      IconSettings.defaultIcon(DateTime(2027, 1, 14)),
      AppIcon.festive,
      reason: 'past where the snow ends, the hat stays',
    );
    expect(IconSettings.defaultIcon(DateTime(2027, 1, 31)), AppIcon.festive);
    expect(
      IconSettings.defaultIcon(DateTime(2027, 2, 28)),
      AppIcon.festive,
      reason: 'the last day of a common February',
    );
    expect(
      IconSettings.defaultIcon(DateTime(2028, 2, 29)),
      AppIcon.festive,
      reason: 'the last day of a leap February',
    );
    expect(IconSettings.defaultIcon(DateTime(2027, 3, 1)), AppIcon.unleashed);
    expect(IconSettings.defaultIcon(DateTime(2028, 3, 1)), AppIcon.unleashed);
  });

  test("the hat's winter is wider than the snow's, on purpose", () {
    // The two windows are separate functions so one moving does not move
    // the other: a date between January 15 and the end of February wears
    // the hat with no snow over it.
    for (final date in [DateTime(2027, 1, 20), DateTime(2027, 2, 28)]) {
      expect(isSnowSeason(date), isFalse);
      expect(isIconSeason(date), isTrue);
    }
    expect(isSnowSeason(DateTime(2027, 1, 14)), isTrue);
    expect(isIconSeason(DateTime(2027, 11, 30)), isFalse);
  });

  test('picking the hat, it stays picked at the next launch', () async {
    await settings.pickIcon(AppIcon.festive);

    final next = IconSettings();
    addTearDown(next.dispose);
    await next.load();

    expect(next.autoSeason, isFalse, reason: 'the pick ended the automatic');
    expect(next.icon, AppIcon.festive);
    expect(keptLines, isEmpty);
  });

  test('and back to the shipped one, it stays shipped', () async {
    SharedPreferences.setMockInitialValues(const <String, Object>{
      'theme.icon': 'festive',
      'theme.icon.auto': false,
    });
    await settings.load();
    expect(settings.icon, AppIcon.festive);

    await settings.pickIcon(AppIcon.unleashed);

    final next = IconSettings();
    addTearDown(next.dispose);
    await next.load();
    expect(next.icon, AppIcon.unleashed);
  });

  test('with the automatic on, the launch re-decides and the stored manual '
      'icon is not the worn one', () async {
    // The stored icon is what the last manual choice left behind. While
    // the automatic is on - the default, nothing stored - the clock wears
    // the icon instead, so the stored opposite is not what comes up.
    final stored = IconSettings.defaultIcon(DateTime.now()) == AppIcon.festive
        ? 'unleashed'
        : 'festive';
    SharedPreferences.setMockInitialValues(<String, Object>{
      'theme.icon': stored,
    });

    await settings.load();

    expect(settings.autoSeason, isTrue);
    expect(settings.icon, IconSettings.defaultIcon(DateTime.now()));
  });

  test('turning the automatic on wears the seasonal icon at the tap', () async {
    SharedPreferences.setMockInitialValues(const <String, Object>{
      'theme.icon': 'unleashed',
      'theme.icon.auto': false,
    });
    await settings.load();
    expect(settings.icon, AppIcon.unleashed);

    await settings.setAutoSeason(true);

    expect(settings.autoSeason, isTrue);
    expect(
      settings.icon,
      IconSettings.defaultIcon(DateTime.now()),
      reason: 'on decides at the tap, not at the next launch',
    );
    final next = IconSettings();
    addTearDown(next.dispose);
    await next.load();
    expect(next.autoSeason, isTrue);
    expect(next.icon, IconSettings.defaultIcon(DateTime.now()));
  });

  test(
    'tapping the worn icon while the automatic is on still turns it off',
    () async {
      // The choice is the point, not a change of icon: even when the worn
      // icon is the one tapped, the tap ends the season's deciding.
      final worn = settings.icon;
      await settings.pickIcon(worn);
      expect(settings.autoSeason, isFalse);
      expect(settings.icon, worn);
    },
  );

  test('a change notifies, and re-stating the value does not', () async {
    var notified = 0;
    settings.addListener(() => notified++);

    final value = settings.icon == AppIcon.festive
        ? AppIcon.unleashed
        : AppIcon.festive;
    await settings.pickIcon(value);
    expect(notified, 1);

    await settings.pickIcon(value);
    expect(notified, 1, reason: 'nothing changed, so nothing redraws');
  });

  test('the switch moves on the tap, not on the write', () async {
    final pending = settings.pickIcon(
      settings.icon == AppIcon.festive ? AppIcon.unleashed : AppIcon.festive,
    );
    expect(settings.autoSeason, isFalse);
    await pending;
  });

  test('an unknown wire value is the default, not a failure', () async {
    // A value this build has not met yet, or one a future build removed:
    // absence of a match is the same answer as absence of the key.
    SharedPreferences.setMockInitialValues(const <String, Object>{
      'theme.icon': 'christmas',
      'theme.icon.auto': false,
    });

    await settings.load();

    expect(settings.icon, IconSettings.defaultIcon(DateTime.now()));
  });

  test('a value of the wrong type is the default, and says so', () async {
    SharedPreferences.setMockInitialValues(const <String, Object>{
      'theme.icon': 42,
      'theme.icon.auto': false,
    });

    await settings.load();

    expect(settings.icon, IconSettings.defaultIcon(DateTime.now()));
    expect(keptLines, [contains('[Icon] ignored 1 stored preference')]);
  });

  test('a store that will not open leaves the default, and says so', () async {
    useUnopenablePrefs();

    await settings.load();

    expect(settings.icon, IconSettings.defaultIcon(DateTime.now()));
    expect(settings.loaded, isFalse);
    expect(keptLines, [contains('[Icon] load failed:')]);
  });

  test('a refused write says which setting did not stick', () async {
    useRefusingPrefs();

    // Both halves of the setting are written - the automatic and the icon
    // are one choice - and both refusals are said, each naming itself.
    final other = settings.icon == AppIcon.festive
        ? AppIcon.unleashed
        : AppIcon.festive;
    await settings.pickIcon(other);

    expect(settings.icon, other);
    expect(keptLines, [
      contains('"theme.icon.auto" did not persist'),
      contains('"theme.icon" did not persist'),
    ]);
  });

  group('the Theme screen', () {
    Widget page({IconSettings? icon}) {
      const page = ThemeSettingsPage();
      return MaterialApp(
        theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
        home: icon == null ? page : IconScope(notifier: icon, child: page),
      );
    }

    /// A loaded [IconSettings] over [stored], for a test that needs a known
    /// starting state: the season default alone would make where the page
    /// starts depend on the date the suite runs on.
    Future<IconSettings> loadedIcon([
      Map<String, Object> stored = const {},
    ]) async {
      SharedPreferences.setMockInitialValues(stored);
      final icon = IconSettings();
      addTearDown(icon.dispose);
      await icon.load();
      return icon;
    }

    /// Records the plugin's calls, so a test can assert which launcher sync
    /// a tap ran. The channel has no handler of its own in a test; without
    /// this the sync's `MissingPluginException` would reach the zone.
    /// `guarded` swallows it either way, but the recorded call keeps the
    /// test about the control, not about the swallow.
    List<MethodCall> recordLauncherCalls(WidgetTester tester) {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('basic_icon_switcher'),
            (call) async {
              calls.add(call);
              return true;
            },
          );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('basic_icon_switcher'),
              null,
            ),
      );
      return calls;
    }

    final row = find.text('Holiday icon');

    // The automatic and snow rows draw switches too, so "the switch" has to
    // name its row - a bare `find.byType(Switch)` would read one of them
    // instead.
    Finder iconSwitch() => find.descendant(
      of: find.ancestor(of: row, matching: find.byType(Row)),
      matching: find.byType(Switch),
    );

    bool switchValue(WidgetTester tester) =>
        tester.widget<Switch>(iconSwitch()).value;

    /// The ring colour a picker entry wears: the accent while worn, the
    /// transparent placeholder while not - so the tap's frame never moves
    /// the picture. Read off the entry's own decoration, because the ring is
    /// the entry's whole selection mark.
    Color ringColor(WidgetTester tester, String wire) {
      final container = tester.widget<Container>(
        find.descendant(
          of: find.byKey(ValueKey('icon-choice-$wire')),
          matching: find.byType(Container),
        ),
      );
      return (container.decoration! as BoxDecoration).border!.top.color;
    }

    const accent = Color(0xFFCC241D);

    testWidgets('shows the switch, and a tap on the row moves it', (
      tester,
    ) async {
      final iconSettings = await loadedIcon(const <String, Object>{
        'theme.icon.auto': false,
        'theme.icon': 'unleashed',
      });
      final calls = recordLauncherCalls(tester);

      await tester.pumpWidget(page(icon: iconSettings));
      expect(row, findsOneWidget);
      expect(switchValue(tester), isFalse);

      await tester.tap(row);
      await tester.pump();
      expect(iconSettings.autoSeason, isTrue);
      expect(
        iconSettings.icon,
        IconSettings.defaultIcon(DateTime.now()),
        reason: 'turning it on decides at once, not at the next launch',
      );
      expect(switchValue(tester), isTrue, reason: 'the switch redraws');

      await tester.tap(iconSwitch());
      await tester.pump();
      expect(iconSettings.autoSeason, isFalse);
      expect(switchValue(tester), isFalse);
      expect(
        iconSettings.icon,
        IconSettings.defaultIcon(DateTime.now()),
        reason: 'off freezes the worn icon, it does not throw it away',
      );

      // Both taps sync the launcher with the worn icon - the seasonal one
      // both times: on decides at the tap, off changes nothing.
      final seasonalCall =
          IconSettings.defaultIcon(DateTime.now()) == AppIcon.festive
          ? 'changeIcon'
          : 'resetIcon';
      expect(calls.map((c) => c.method), [seasonalCall, seasonalCall]);
    });

    testWidgets('the picker lists every icon, a tap wears it and turns the '
        'automatic off', (tester) async {
      // The automatic on: the switch is on and the worn icon is the
      // season's - whichever that is, the suite must not depend on it.
      final iconSettings = await loadedIcon(const <String, Object>{
        'theme.icon.auto': true,
      });
      final calls = recordLauncherCalls(tester);

      await tester.pumpWidget(page(icon: iconSettings));

      // Both entries are there - as preview images with nothing else - and
      // the worn one is the one that starts ringed.
      final unleashed = find.byKey(const ValueKey('icon-choice-unleashed'));
      final festive = find.byKey(const ValueKey('icon-choice-festive'));
      expect(unleashed, findsOneWidget);
      expect(festive, findsOneWidget);
      expect(switchValue(tester), isTrue);

      final seasonal = IconSettings.defaultIcon(DateTime.now());
      final wornEntry = seasonal == AppIcon.festive ? festive : unleashed;
      final otherEntry = seasonal == AppIcon.festive ? unleashed : festive;
      final otherWire = seasonal == AppIcon.festive ? 'unleashed' : 'festive';
      final picked = seasonal == AppIcon.festive
          ? AppIcon.unleashed
          : AppIcon.festive;
      expect(
        ringColor(tester, seasonal.wire),
        accent,
        reason: 'the worn entry carries the ring',
      );
      expect(ringColor(tester, otherWire), Colors.transparent);

      await tester.tap(otherEntry);
      await tester.pump();
      expect(iconSettings.icon, picked);
      expect(ringColor(tester, otherWire), accent);
      expect(
        ringColor(tester, wornEntry == festive ? 'festive' : 'unleashed'),
        Colors.transparent,
        reason: 'exactly one entry is ever ringed',
      );
      expect(
        iconSettings.autoSeason,
        isFalse,
        reason: 'a manual choice ends the automatic',
      );
      expect(
        switchValue(tester),
        isFalse,
        reason: 'the switch turns itself off',
      );

      expect(calls, hasLength(1));
      expect(
        calls.single.method,
        otherWire == 'festive' ? 'changeIcon' : 'resetIcon',
        reason: 'the tap syncs the launcher with the picked icon',
      );
    });

    testWidgets('has no picker and no switch where nothing was handed down', (
      tester,
    ) async {
      await tester.pumpWidget(page());
      expect(row, findsNothing);
      expect(
        find.byType(Image),
        findsNothing,
        reason: 'the icon picker is not drawn either',
      );
      // The two automatic rows are the only switches on the page, and both
      // of them are on - the defaults, one per axis.
      final switches = tester.widgetList<Switch>(find.byType(Switch));
      expect(switches, hasLength(2));
      expect(switches.every((s) => s.value), isTrue);
    });
  });

  group('syncLauncherIcon', () {
    // Android and iOS take the same method-channel call, and the desktops
    // would read a Flutter asset instead - so these run as android, which is
    // the shape with the most arguments. Plain `test`, not `testWidgets`:
    // the override below would otherwise outlive the test body and fail the
    // binding's foundation-vars invariant, and no widget tree is needed.
    late List<MethodCall> calls;

    setUp(() {
      calls = <MethodCall>[];
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      // The desktop path loads the PNG through `rootBundle` before it
      // invokes anything, and in a test `rootBundle` goes out through the
      // `flutter/assets` channel, which has no handler of its own. Without
      // one the macOS case below would throw "Unable to load asset" instead
      // of reaching the method channel. Every asset answers the same
      // placeholder: these tests assert the call went out, not what it
      // carried.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler('flutter/assets', (message) async {
            final placeholder = Uint8List.fromList(const <int>[0, 0, 0, 0]);
            return ByteData.view(placeholder.buffer);
          });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('basic_icon_switcher'),
            (call) async {
              calls.add(call);
              return true;
            },
          );
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('basic_icon_switcher'),
              null,
            );
      });
    });

    test(
      'festive changes to the festive icon, every argument mapped',
      () async {
        await syncLauncherIcon(AppIcon.festive);

        expect(calls, hasLength(1));
        final call = calls.single;
        expect(call.method, 'changeIcon');
        final args = call.arguments as Map<Object?, Object?>;
        expect(args['iconName'], 'Festive');
        expect(
          args['iconActivityAlias'],
          'com.darkflippers.qunleashed.Festive',
        );
      },
    );

    test('the shipped icon resets', () async {
      await syncLauncherIcon(AppIcon.unleashed);

      expect(calls, hasLength(1));
      expect(calls.single.method, 'resetIcon');
    });

    test('macOS hands over the PNG bytes, not the icon name', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;

      await syncLauncherIcon(AppIcon.festive);

      // The desktops load the asset's bytes and send them as `iconData`,
      // never the icon name - the plugin's own method-channel layer sends
      // `changeIcon` with `iconData` for them, not `changeDesktopIcon`.
      expect(calls, hasLength(1));
      expect(calls.single.method, 'changeIcon');
      expect(
        (calls.single.arguments as Map<Object?, Object?>)['iconData'],
        isNotNull,
        reason: 'the desktops are handed the PNG bytes to draw',
      );
    });

    test('every desktop is handed the same festive PNG', () async {
      // The desktops no longer pick a per-platform festive asset: macOS hands
      // the image to `NSWorkspace`, which draws it with the system's own
      // squircle and glass, and Linux and Windows draw the rounded artwork as
      // it stands. None of the three needs a differently shaped festive icon,
      // so all are handed the one file.
      final requested = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler('flutter/assets', (message) async {
            final data = message as ByteData;
            final bytes = data.buffer.asUint8List(
              data.offsetInBytes,
              data.lengthInBytes,
            );
            requested.add(String.fromCharCodes(bytes));
            return ByteData.view(
              Uint8List.fromList(const <int>[0, 0, 0, 0]).buffer,
            );
          });

      for (final platform in [
        TargetPlatform.macOS,
        TargetPlatform.linux,
        TargetPlatform.windows,
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        calls.clear();
        await syncLauncherIcon(AppIcon.festive);
        expect(calls.single.method, 'changeIcon');
        expect(
          (calls.single.arguments as Map<Object?, Object?>)['iconData'],
          isNotNull,
          reason: '$platform is handed the PNG bytes to draw',
        );
      }

      expect(requested, isNotEmpty);
      expect(
        requested,
        everyElement('assets/pic/app/app_icon_festive.png'),
        reason: 'no desktop wears a differently shaped festive icon',
      );
    });
  });

  // `main()` owns the read, and it has to land before the first frame: the
  // desktops and the web wear a switched icon only for the session, so the
  // launch-time sync runs with this. Read from the source, as
  // `snow_settings_test.dart` does for snow.
  test('main() reads it before the app is put up, and hands it over', () {
    final whole = File('lib/main.dart').readAsStringSync();
    final start = whole.indexOf('Future<void> _runApp(');
    expect(start, isNonNegative, reason: '_runApp has moved');
    final source = whole.substring(start);
    final read = source.indexOf('await icon.load()');
    final run = source.indexOf(RegExp(r'(?<![\w])runApp\('));

    expect(read, isNonNegative, reason: 'nothing awaits the stored choice');
    expect(run, isNonNegative);
    expect(
      read,
      lessThan(run),
      reason: 'the first frame is drawn before the stored choice is read',
    );
    expect(
      source,
      contains('icon: icon'),
      reason:
          'the app is handed no icon settings, so the Theme screen draws '
          'no switch and the launcher never syncs',
    );
  });
}
