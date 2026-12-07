import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/app/rail_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'kept_lines.dart';
import 'refusing_prefs.dart';
import 'unopenable_prefs.dart';

/// Remembering whether the side bar of a wide window shows its names.
///
/// Not a `static final instance` - `main()` builds it and the shell is handed
/// it (ADR 0002) - so each test builds its own and there is no state to
/// `reset()` between them.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late RailSettings settings;

  setUp(() {
    recordKeptLines();
    SharedPreferences.setMockInitialValues(const {});
    settings = RailSettings();
    addTearDown(settings.dispose);
  });

  test('the names are shown until the user folds them away', () async {
    expect(settings.expanded, isTrue, reason: 'before the read');
    await settings.load();
    expect(settings.expanded, isTrue, reason: 'with nothing stored');
    expect(keptLines, isEmpty, reason: 'nothing stored is not a failure');
  });

  test('a folded bar stays folded at the next launch', () async {
    await settings.setExpanded(false);

    final next = RailSettings();
    addTearDown(next.dispose);
    await next.load();

    expect(next.expanded, isFalse);
    expect(keptLines, isEmpty);
  });

  test('and an opened one stays open', () async {
    // The other value, so a store that wrote a constant would fail here
    // rather than pass the case above by writing `false` every time.
    SharedPreferences.setMockInitialValues(const <String, Object>{
      'nav.rail_expanded': false,
    });
    await settings.load();
    expect(settings.expanded, isFalse);

    await settings.setExpanded(true);

    final next = RailSettings();
    addTearDown(next.dispose);
    await next.load();
    expect(next.expanded, isTrue);
  });

  test('a change notifies, and re-stating the value does not', () async {
    var notified = 0;
    settings.addListener(() => notified++);

    await settings.setExpanded(false);
    expect(notified, 1);
    expect(settings.expanded, isFalse);

    await settings.setExpanded(false);
    expect(notified, 1, reason: 'nothing changed, so nothing redraws');
  });

  test('the bar folds on the press, not on the write', () async {
    // Nothing awaits `setExpanded` on the way to the next frame.
    final pending = settings.setExpanded(false);
    expect(settings.expanded, isFalse);
    await pending;
  });

  test('a value of the wrong type is the default, and says so', () async {
    SharedPreferences.setMockInitialValues(const <String, Object>{
      'nav.rail_expanded': 'no',
    });

    await settings.load();

    expect(settings.expanded, isTrue);
    expect(keptLines, [contains('[Rail] ignored 1 stored preference')]);
  });

  test(
    'a store that will not open leaves the names shown, and says so',
    () async {
      useUnopenablePrefs();

      await settings.load();

      expect(settings.expanded, isTrue);
      expect(settings.loaded, isFalse);
      expect(keptLines, [contains('[Rail] load failed:')]);
    },
  );

  test('a refused write says which setting did not stick', () async {
    useRefusingPrefs();

    await settings.setExpanded(false);

    // Folded for the rest of the session all the same: the press is applied
    // before the write is attempted.
    expect(settings.expanded, isFalse);
    expect(keptLines, [contains('"nav.rail_expanded" did not persist')]);
  });

  // `main()` owns the read, and it has to land before the first frame or a
  // bar the user folded opens at every launch and folds again a moment later.
  // Pumping `main()` is not on offer, so this reads the source, the way
  // `archive_sort_settings_test.dart` checks the shell's read of the sort. It
  // is a weak test; it is stronger than the nothing it replaces.
  test('main() reads it before the app is put up, and hands it over', () {
    // `_runApp`'s own body: the setup window has a `runApp` of its own
    // further up the file, and `main()` calls `_runApp(` above both.
    final whole = File('lib/main.dart').readAsStringSync();
    final start = whole.indexOf('Future<void> _runApp(');
    expect(start, isNonNegative, reason: '_runApp has moved');
    final source = whole.substring(start);
    final read = source.indexOf('await rail.load()');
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
      contains('rail: rail'),
      reason: 'the app builds an unread store of its own instead',
    );
  });
}
