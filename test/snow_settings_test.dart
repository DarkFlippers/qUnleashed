import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/option/pages/theme.dart';
import 'package:qunleashed/theme/snow/scope.dart';
import 'package:qunleashed/theme/snow/settings.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'kept_lines.dart';
import 'refusing_prefs.dart';
import 'unopenable_prefs.dart';

/// Remembering whether the user wants the holiday snow, and the switch on the
/// Theme screen that says so.
///
/// Not a `static final instance` - `_runApp` builds it (ADR 0002) - so each
/// test builds its own and there is no state to `reset()` between them.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SnowSettings settings;

  setUp(() {
    recordKeptLines();
    SharedPreferences.setMockInitialValues(const {});
    settings = SnowSettings();
    addTearDown(settings.dispose);
  });

  test('snow is on until the user turns it off', () async {
    expect(settings.enabled, isTrue, reason: 'before the read');
    await settings.load();
    expect(settings.enabled, isTrue, reason: 'with nothing stored');
    expect(keptLines, isEmpty, reason: 'nothing stored is not a failure');
  });

  test('turned off, it stays off at the next launch', () async {
    await settings.setEnabled(false);

    final next = SnowSettings();
    addTearDown(next.dispose);
    await next.load();

    expect(next.enabled, isFalse);
    expect(keptLines, isEmpty);
  });

  test('and turned back on, it stays on', () async {
    // The other value, so a store that wrote a constant would fail here
    // rather than pass the case above by writing `false` every time.
    SharedPreferences.setMockInitialValues(const <String, Object>{
      'theme.snow': false,
    });
    await settings.load();
    expect(settings.enabled, isFalse);

    await settings.setEnabled(true);

    final next = SnowSettings();
    addTearDown(next.dispose);
    await next.load();
    expect(next.enabled, isTrue);
  });

  test('a change notifies, and re-stating the value does not', () async {
    var notified = 0;
    settings.addListener(() => notified++);

    await settings.setEnabled(false);
    expect(notified, 1);

    await settings.setEnabled(false);
    expect(notified, 1, reason: 'nothing changed, so nothing redraws');
  });

  test('the snow stops on the tap, not on the write', () async {
    final pending = settings.setEnabled(false);
    expect(settings.enabled, isFalse);
    await pending;
  });

  test('a value of the wrong type is the default, and says so', () async {
    SharedPreferences.setMockInitialValues(const <String, Object>{
      'theme.snow': 'no',
    });

    await settings.load();

    expect(settings.enabled, isTrue);
    expect(keptLines, [contains('[Snow] ignored 1 stored preference')]);
  });

  test('a store that will not open leaves it on, and says so', () async {
    useUnopenablePrefs();

    await settings.load();

    expect(settings.enabled, isTrue);
    expect(settings.loaded, isFalse);
    expect(keptLines, [contains('[Snow] load failed:')]);
  });

  test('a refused write says which setting did not stick', () async {
    useRefusingPrefs();

    await settings.setEnabled(false);

    expect(settings.enabled, isFalse);
    expect(keptLines, [contains('"theme.snow" did not persist')]);
  });

  group('the Theme screen', () {
    Widget page({SnowSettings? snow}) {
      const page = ThemeSettingsPage();
      return MaterialApp(
        theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
        home: snow == null ? page : SnowScope(notifier: snow, child: page),
      );
    }

    final row = find.text('Holiday snow');

    // The automatic rows draw switches too, and they sit above this row, so
    // "the switch" has to name its row - a bare `find.byType(Switch)` would
    // read one of the automatic switches instead.
    Finder snowSwitch() => find.descendant(
      of: find.ancestor(of: row, matching: find.byType(Row)),
      matching: find.byType(Switch),
    );

    bool switchValue(WidgetTester tester) =>
        tester.widget<Switch>(snowSwitch()).value;

    testWidgets('shows the switch, and a tap on the row moves it', (
      tester,
    ) async {
      await tester.pumpWidget(page(snow: settings));
      expect(row, findsOneWidget);
      expect(switchValue(tester), isTrue);

      await tester.tap(row);
      await tester.pump();
      expect(settings.enabled, isFalse);
      expect(switchValue(tester), isFalse, reason: 'the switch redraws');

      await tester.tap(snowSwitch());
      await tester.pump();
      expect(settings.enabled, isTrue);
      expect(switchValue(tester), isTrue);
    });

    testWidgets('has no switch where nothing was handed down', (tester) async {
      await tester.pumpWidget(page());
      expect(row, findsNothing);
      // The two automatic rows are the only switches on the page, and both
      // of them are on - the defaults, one per axis.
      final switches = tester.widgetList<Switch>(find.byType(Switch));
      expect(switches, hasLength(2));
      expect(switches.every((s) => s.value), isTrue);
    });
  });

  // `main()` owns the read, and it has to land before the first frame or
  // snow the user turned off falls at every launch until it does. Read from
  // the source, as `rail_settings_test.dart` does for the side bar, because
  // pumping `main()` is not on offer.
  test('main() reads it before the app is put up, and hands it over', () {
    final whole = File('lib/main.dart').readAsStringSync();
    final start = whole.indexOf('Future<void> _runApp(');
    expect(start, isNonNegative, reason: '_runApp has moved');
    final source = whole.substring(start);
    final read = source.indexOf('await snow.load()');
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
      contains('snow: snow'),
      reason: 'the app is handed no settings, so no snow ever falls',
    );
  });
}
