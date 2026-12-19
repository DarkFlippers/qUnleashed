import 'dart:io';

import 'package:dartufbt/dartufbt.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/assembler/controller.dart';
import 'package:qunleashed/services/localization/controller.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'kept_lines.dart';
import 'refusing_prefs.dart';
import 'unopenable_prefs.dart';

/// The three preference reads `_initCore` awaits — #124.
///
/// They are not settings stores: no memo, no `loaded`, and each is called
/// once from `_initCore`. What they share is position. A rejection from any
/// of them happens before there is a UI, so it is not a setting that falls
/// back - it is an app that never appears. `main` awaits `_initCore` ahead
/// of `runApp`; `widgetMain` awaits it with no UI at all.
///
/// The error was never lost, exactly: `installUncaughtHandlers` keeps it.
/// But `history` is in memory and there is no log screen without `runApp`,
/// so it died with the process. That is the whole of the fix; the defaults
/// were already sane.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(recordKeptLines);

  setUp(() {
    clearKeptLines();
    SharedPreferences.setMockInitialValues(const {});
  });

  group('QAppThemeController.loadThemeMode', () {
    final theme = QAppThemeController.instance;

    // The controller is a singleton, so these run in an order that leaves
    // each case a known state: the migration cases run first, while it
    // still holds the defaults - both axes automatic.

    test('an old firmware or system mode keeps both axes automatic', () async {
      for (final mode in const ['firmware', 'system']) {
        SharedPreferences.setMockInitialValues({'theme.mode': mode});

        await theme.loadThemeMode();

        expect(theme.brightnessChoice, QBrightness.system);
        expect(theme.accentChoice.color, isNull);
        expect(keptLines, isEmpty);
      }
    });

    test('an old dark mode migrates onto the brightness axis', () async {
      SharedPreferences.setMockInitialValues(const {'theme.mode': 'dark'});

      await theme.loadThemeMode();

      expect(theme.brightnessChoice, QBrightness.dark);
      expect(
        theme.accentChoice.color,
        isNull,
        reason: 'the accent was never one enum\'s to move',
      );
    });

    test('an old light mode migrates the same way', () async {
      SharedPreferences.setMockInitialValues(const {'theme.mode': 'light'});

      await theme.loadThemeMode();

      expect(theme.brightnessChoice, QBrightness.light);
      expect(theme.accentChoice.color, isNull);
    });

    test('stored axes come back', () async {
      SharedPreferences.setMockInitialValues(const {
        'theme.brightness': 'light',
        'theme.accent': '0xFF589DFF',
      });

      await theme.loadThemeMode();

      expect(theme.brightnessChoice, QBrightness.light);
      expect(theme.accentChoice.color, const Color(0xFF589DFF));
      expect(keptLines, isEmpty);
    });

    test('an accent stored as the firmware comes back automatic', () async {
      // The manual colour above must not survive: the axis reads its own
      // key, and `firmware` hands it back to the firmware.
      SharedPreferences.setMockInitialValues(const {
        'theme.accent': 'firmware',
      });

      await theme.loadThemeMode();

      expect(theme.accentChoice.color, isNull);
      expect(theme.brightnessChoice, QBrightness.light, reason: 'untouched');
    });

    test('a store that will not open leaves what it had and says so', () async {
      useUnopenablePrefs();
      final before = (theme.brightnessChoice, theme.accentChoice.color);

      await expectLater(theme.loadThemeMode(), completes);

      expect((theme.brightnessChoice, theme.accentChoice.color), before);
      final kept = keptAbout('[AppTheme] load failed');
      expect(kept, hasLength(1));
      expect(kept.single, contains('could not be opened'));
    });

    // An int under a String key. PrefsReader records it and returns null -
    // its widening is int-to-double only, so `0.0 is String` is false and
    // this falls through to the tally. Before, `99 as String?` threw out of
    // the cast and took the launch with it.
    test('a wrong-typed axis is the default, named', () async {
      SharedPreferences.setMockInitialValues(const {
        'theme.brightness': 99,
        'theme.accent': 99,
      });
      final before = (theme.brightnessChoice, theme.accentChoice.color);

      await theme.loadThemeMode();

      expect((theme.brightnessChoice, theme.accentChoice.color), before);
      final kept = keptAbout('[AppTheme]');
      expect(kept, hasLength(1));
      expect(kept.single, contains('theme.brightness'));
      expect(kept.single, contains('theme.accent'));
    });
  });

  group('QLocaleController.loadLocale', () {
    final locale = QLocaleController.instance;
    tearDown(() => locale.setLocale(null));

    test('a stored locale comes back', () async {
      SharedPreferences.setMockInitialValues(const {'locale.code': 'ru'});

      await locale.loadLocale();

      expect(locale.locale, const Locale('ru'));
      expect(keptLines, isEmpty);
    });

    test('a store that will not open leaves what it had and says so', () async {
      useUnopenablePrefs();

      await expectLater(locale.loadLocale(), completes);

      expect(locale.locale, isNull, reason: 'still following the system');
      final kept = keptAbout('[Locale] load failed');
      expect(kept, hasLength(1));
      expect(kept.single, contains('could not be opened'));
    });

    test('a wrong-typed locale is the default, named', () async {
      SharedPreferences.setMockInitialValues(const {'locale.code': 99});

      await locale.loadLocale();

      expect(locale.locale, isNull);
      final kept = keptAbout('[Locale]');
      expect(kept, hasLength(1));
      expect(kept.single, contains('locale.code'));
    });
  });

  // The write half of the controller above. The language page wraps
  // `setLocale` in a `VoidCallback`, which discards the future, so until #313
  // a store that would not open reached the zone as an unlabelled
  // `[uncaught]` naming no setting, and a store that refused the write said
  // nothing at all.
  group('QLocaleController.setLocale', () {
    final locale = QLocaleController.instance;
    tearDown(() => locale.setLocale(null));

    // Both of the next two name `locale.code` and say "did not persist", so
    // each also asserts the reason - otherwise they are one test written
    // twice and swapping the two stores leaves both green.
    test('a store that will not open says which setting went back', () async {
      useUnopenablePrefs();

      await expectLater(locale.setLocale(const Locale('ru')), completes);

      expect(
        keptLines.where((l) => l.contains('locale.code')),
        isNotEmpty,
        reason: 'the caller discards the future and cannot see a throw',
      );
      expect(
        keptLines.where((l) => l.contains('could not be opened')),
        isNotEmpty,
      );
    });

    test('a store that refuses the write says so too', () async {
      useRefusingPrefs();

      await locale.setLocale(const Locale('ru'));

      expect(keptLines.where((l) => l.contains('did not persist')), isNotEmpty);
      expect(
        keptLines.where((l) => l.contains('refused the write')),
        isNotEmpty,
        reason: 'and not the unopenable store\'s reason',
      );
    });

    // The round trip. The two failure cases above would both pass against a
    // write that stored the wrong value, or the wrong key.
    test('a language that persisted is what the next launch reads', () async {
      await locale.setLocale(const Locale('ru'));

      SharedPreferences.resetStatic();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('locale.code'), 'ru');
      expect(keptLines, isEmpty, reason: 'a write that worked says nothing');
    });

    // #120's rule: the choice stays where the user put it and takes itself
    // back at the next launch, rather than snapping back under them.
    test('keeps the language on screen either way', () async {
      useRefusingPrefs();

      await locale.setLocale(const Locale('ru'));

      expect(locale.locale, const Locale('ru'));
    });

    test('following the system removes the preference', () async {
      SharedPreferences.setMockInitialValues(const {'locale.code': 'ru'});
      await locale.loadLocale();

      await locale.setLocale(null);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('locale.code'), isNull);
      expect(keptLines, isEmpty, reason: 'a removal that worked says nothing');
    });
  });

  group('AssemblerController.loadSettings', () {
    final assembler = AssemblerController.instance;

    setUp(() {
      // Otherwise every case below runs refreshStatus against whatever is in
      // this machine's own ~/.ufbt, which is neither deterministic nor the
      // thing being tested.
      assembler.readStatus = () => const UfbtStatus(
        stateDir: '',
        downloadDir: '',
        toolchainDir: '',
        sdkDir: '',
        previousTask: null,
        toolchain: UfbtToolchainInfo(
          archDir: '',
          version: '',
          url: '',
          installedVersion: null,
          isDeployed: false,
        ),
      );
    });

    test('everything stored comes back', () async {
      SharedPreferences.setMockInitialValues(const {
        'assembler_custom_index_url': 'https://index.example/idx.json',
        'assembler_backend': 'server',
      });

      await assembler.loadSettings();

      expect(assembler.customIndexUrl, 'https://index.example/idx.json');
      expect(assembler.preference, AssemblerBackendPreference.server);
      expect(keptLines, isEmpty);
    });

    test('a store that will not open leaves what it had and says so', () async {
      // None of the three has a reset() - they are read once from main()
      // and never again - so this asserts against what the singleton held
      // coming in rather than against the class defaults.
      final before = (
        assembler.sdkSource,
        assembler.customIndexUrl,
        assembler.preference,
      );
      useUnopenablePrefs();

      await expectLater(assembler.loadSettings(), completes);

      expect(
        (assembler.sdkSource, assembler.customIndexUrl, assembler.preference),
        before,
        reason: 'nothing was touched',
      );
      final kept = keptAbout('[Assembler] load failed');
      expect(kept, hasLength(1));
      expect(kept.single, contains('could not be opened'));
    });

    // refreshStatus decodes the ufbt state files, reads the toolchain
    // manifests and shells out to `uname`, and loadSettings is awaited by
    // _initCore - so before #124 a half-written state file after a power cut
    // was a launch with no UI, from a file the app itself wrote.
    test(
      'a status probe that throws does not take the launch with it',
      () async {
        assembler.readStatus = () =>
            throw const FileSystemException('ufbt_state.json');

        await expectLater(assembler.loadSettings(), completes);

        final kept = keptAbout('[Assembler] status failed');
        expect(kept, hasLength(1));
        expect(kept.single, contains('ufbt_state.json'));
      },
    );

    // Three keys, so this is the one that can show the tally counting and
    // naming more than one.
    test('two wrong-typed keys are one entry that names both', () async {
      SharedPreferences.setMockInitialValues(const {
        'assembler_sdk_source': 99,
        'assembler_custom_index_url': 'https://index.example/idx.json',
        'assembler_backend': 99,
      });

      await assembler.loadSettings();

      expect(
        assembler.customIndexUrl,
        'https://index.example/idx.json',
        reason: 'the good key still landed',
      );
      final kept = keptAbout('[Assembler]');
      expect(kept, hasLength(1));
      expect(kept.single, contains('ignored 2'));
      expect(
        kept.single,
        contains('assembler_sdk_source, assembler_backend'),
        reason: 'named, and in the order they were read',
      );
    });
  });
}
