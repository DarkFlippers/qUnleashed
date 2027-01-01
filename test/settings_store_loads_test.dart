import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/archive/map/data/settings.dart';
import 'package:qunleashed/services/home_widget/settings.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'kept_lines.dart';
import 'refusing_prefs.dart';
import 'source_code.dart';
import 'unopenable_prefs.dart';

/// What a settings store does with a read it cannot complete — #123.
///
/// Two failures, and they want opposite answers. A store that will not open
/// loses everything, and `load()` memoises, so before #123 the rejection was
/// latched and handed to every later caller for the life of the process. A
/// single key of the wrong type loses one setting, and `getBool` and friends
/// are casts, so before #123 it threw and took every key read after it.
///
/// The second is the one that happens in a shipped build: `_initCore` reads
/// preferences through three other controllers before `runApp`, so a store
/// that will not open stops the app long before these two are reached (#124).
///
/// `DeviceSettings` is the third store with this shape and has its own file.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(recordKeptLines);

  final map = MapSettings.instance;
  final widgets = HomeWidgetSettings.instance;

  setUp(() {
    clearKeptLines();
    SharedPreferences.setMockInitialValues(const {});
    map.reset();
    widgets.reset();
  });

  tearDown(() {
    map.reset();
    widgets.reset();
  });

  // The half of load() that no field shows. Counting platform reads would
  // measure SharedPreferences rather than this - getInstance memoises too,
  // so a second call is served from its cache whether or not this class
  // holds a memo of its own. What this class decides is how many times the
  // fields are filled and the listeners told.
  group('the read behind every store', () {
    late int notifications;
    void count() => notifications += 1;

    setUp(() {
      notifications = 0;
      map.reset();
      map.addListener(count);
      addTearDown(() => map.removeListener(count));
    });

    test('fills the fields once for two callers arriving together', () async {
      await Future.wait([map.load(), map.load()]);

      expect(notifications, 1);
    });

    test('does not do it again once it has', () async {
      await map.load();
      await map.load();

      expect(notifications, 1);
    });

    // Counting a re-read after reset() would measure SharedPreferences, not
    // this: getInstance memoises too, so a second load() serves from its
    // cache and never reaches the store below. What reset() owns is the
    // flag, and the release of the memo after a failure is covered by the
    // unopenable cases further down.
    test('leaves the store ready to read again after a reset', () async {
      await map.load();
      expect(map.loaded, isTrue);

      map.reset();

      expect(map.loaded, isFalse);
    });
  });

  group('MapSettings', () {
    // A non-default value for every key the store reads, so a test can tell
    // "this came from disk" from "this is the initialiser".
    const stored = <String, Object>{
      'map.tiles.provider': 'osm',
      'map.tiles.appearance': 'dark',
      'map.tiles.design.carto.light': 'light_all',
      'map.tiles.key.stadia': 'a-key',
      'map.tiles.custom.url': 'https://tiles.example/{z}/{x}/{y}.png',
      'map.tiles.custom.subdomains': 'a,b',
      'map.tiles.custom.max_zoom': 12.0,
      'map.tiles.retina': false,
      'map.follow.auto_center': true,
      'map.follow.track_device': true,
      'map.scan.subfolders': false,
    };

    /// Every field the store publishes, so one matcher covers all of them.
    Map<String, Object?> snapshot() => {
      'provider': map.provider.id,
      'appearance': map.appearance,
      'design': map.designOf(cartoProvider(l10nGlobal), dark: false).id,
      'key': map.keyOf(stadiaProvider(l10nGlobal)),
      'customUrl': map.customUrl,
      'customSubdomains': map.customSubdomains,
      'customMaxZoom': map.customMaxZoom,
      'retina': map.retina,
      'autoCenter': map.autoCenter,
      'trackDevice': map.trackDevice,
      'scanSubfolders': map.scanSubfolders,
    };

    late Map<String, Object?> defaults;
    setUp(() => defaults = snapshot());

    test('everything stored comes back, per-provider keys included', () async {
      SharedPreferences.setMockInitialValues(stored);

      await map.load();

      expect(map.provider.id, 'osm');
      expect(map.appearance, MapAppearance.dark);
      expect(
        map.designOf(cartoProvider(l10nGlobal), dark: false).id,
        'light_all',
      );
      expect(map.keyOf(stadiaProvider(l10nGlobal)), 'a-key');
      expect(map.customUrl, 'https://tiles.example/{z}/{x}/{y}.png');
      expect(map.customSubdomains, 'a,b');
      expect(map.customMaxZoom, 12.0);
      expect(map.retina, isFalse);
      expect(map.autoCenter, isTrue);
      expect(map.trackDevice, isTrue);
      expect(map.scanSubfolders, isFalse);
      expect(map.loaded, isTrue);
      expect(keptLines, isEmpty, reason: 'a clean read says nothing');
    });

    test('nothing stored is the documented default, not an error', () async {
      await map.load();

      expect(snapshot(), defaults);
      expect(keptLines, isEmpty);
    });

    // Pins keyOf, not the isNotEmpty guard in _load: an entry holding '' and
    // no entry at all are the same through keyOf, so dropping that guard is
    // invisible here and stays unpinned on purpose.
    test('an empty stored key reads as no key', () async {
      SharedPreferences.setMockInitialValues(const {
        'map.tiles.key.stadia': '',
      });

      await map.load();

      expect(map.keyOf(stadiaProvider(l10nGlobal)), isEmpty);
      expect(map.hasKey(stadiaProvider(l10nGlobal)), isFalse);
    });

    // 12 and 12.0 are the same zoom, and Android's legacy plugin passes a
    // native putInt straight through as an int.
    test('a whole number under a double key is that number', () async {
      SharedPreferences.setMockInitialValues(const {
        'map.tiles.custom.max_zoom': 12,
      });

      await map.load();

      expect(map.customMaxZoom, 12.0);
      expect(keptLines, isEmpty, reason: 'not a mismatch');
    });

    // The value reaches TileLayer.maxZoom, where 0 draws nothing. A stored
    // 0.0 was always readable; the int widening only adds a second route to
    // it, so this closes an old hole rather than one the widening opened.
    test('a stored zoom outside the accepted range is clamped', () async {
      SharedPreferences.setMockInitialValues(const {
        'map.tiles.custom.max_zoom': 0,
      });

      await map.load();

      expect(map.customMaxZoom, MapSettings.minCustomZoom);
    });

    test('a load notifies, so a page built before it repaints', () async {
      SharedPreferences.setMockInitialValues(stored);
      var notifications = 0;
      void count() => notifications++;
      map.addListener(count);
      addTearDown(() => map.removeListener(count));

      await map.load();

      expect(notifications, 1);
      expect(map.retina, isFalse, reason: 'the listener saw the stored value');
    });

    // One case per key rather than one case overall: whichever order _load
    // reads in, every key gets a turn at being the bad one. A read that
    // stopped at the first mismatch would fail every case but the last.
    //
    // The wrong value is an int wherever the key holds anything but a double,
    // which is what pins the `0.0 is T` half of PrefsReader's widening -
    // without it `99.toDouble() as bool` throws out of the reader and takes
    // the whole store with it, which is the regression the class prevents.
    for (final bad in stored.keys) {
      test('a wrong-typed $bad costs that key and nothing else', () async {
        SharedPreferences.setMockInitialValues(<String, Object>{
          ...stored,
          bad: stored[bad] is double ? 'not-a-number' : 99,
        });

        await map.load();

        final now = snapshot();
        final reverted = _mapFieldFor(bad);
        for (final field in now.keys) {
          expect(
            now[field],
            field == reverted ? defaults[field] : isNot(defaults[field]),
            reason: '$field after a bad $bad',
          );
        }
        expect(map.loaded, isTrue, reason: 'one key, not the read');
        final kept = keptAbout('[MapSettings]');
        expect(kept, hasLength(1));
        expect(kept.single, contains(bad));
      });
    }

    // The tally is the whole reason PrefsReader collects instead of logging:
    // one entry per load, counted, naming every key, in the order they were
    // read. With one bad key a hard-coded "1" and a .first would both pass.
    test('two wrong-typed keys are one entry that names both', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        ...stored,
        'map.tiles.provider': 99,
        'map.scan.subfolders': 99,
      });

      await map.load();

      final kept = keptAbout('[MapSettings]');
      expect(kept, hasLength(1));
      expect(kept.single, contains('ignored 2'));
      expect(
        kept.single,
        contains('map.tiles.provider, map.scan.subfolders'),
        reason: 'named, and in the order they were read',
      );
      expect(map.provider.id, defaults['provider']);
      expect(map.scanSubfolders, defaults['scanSubfolders']);
      expect(map.retina, isFalse, reason: 'a third key still landed');
    });

    test(
      'a store that will not open leaves the defaults and says so',
      () async {
        useUnopenablePrefs();

        await expectLater(map.load(), completes);

        expect(snapshot(), defaults);
        expect(map.loaded, isFalse);
        final kept = keptAbout('[MapSettings] load failed');
        expect(kept, hasLength(1));
        expect(kept.single, contains('could not be opened'));
        // The entry goes through LogService.describe, so it carries whatever
        // stack the rejection had. Here that is the harness's: `flutter test`
        // runs inside a stack_trace chaining zone that supplies one even for a
        // PlatformException, which in the app arrives bare. What this pins is
        // that describe is called at all - swap it for a plain `$e` and the
        // trace disappears for the errors that do carry one.
        expect(kept.single, contains('\n'));
      },
    );

    // #124 guarded the three reads main() makes before runApp, so a store
    // that will not open no longer stops the app - which means this catch
    // is reachable in a running session, and a transient fault should heal
    // on the next read rather than pin the defaults for the process.
    test('a failed read is retried by the next caller', () async {
      useUnopenablePrefs();

      await map.load();
      expect(map.loaded, isFalse);

      SharedPreferences.setMockInitialValues(stored);
      await map.load();

      expect(map.provider.id, 'osm', reason: 'read again, not memoised');
      expect(map.loaded, isTrue);
    });

    test('reset puts every field back', () async {
      SharedPreferences.setMockInitialValues(stored);
      await map.load();
      expect(snapshot(), isNot(defaults));

      map.reset();

      expect(snapshot(), defaults);
      expect(map.loaded, isFalse);
    });
  });

  group('HomeWidgetSettings', () {
    const stored = <String, Object>{
      'home_widget.theme': 'material',
      'home_widget.icon_style': 'tinted',
      'home_widget.border': 'accent',
      'home_widget.caption': false,
      'home_widget.caption_size': 'large',
    };

    Map<String, Object?> snapshot() => {
      'theme': widgets.theme,
      'iconStyle': widgets.iconStyle,
      'border': widgets.border,
      'captionShown': widgets.captionShown,
      'captionSize': widgets.captionSize,
    };

    late Map<String, Object?> defaults;
    late List<Map<String, Object>> pushed;

    setUp(() {
      defaults = snapshot();
      pushed = <Map<String, Object>>[];
      widgets.push = (settings) async => pushed.add(settings);
      // reset() puts the real push back, and the file's tearDown runs it.
    });

    test('everything stored comes back', () async {
      SharedPreferences.setMockInitialValues(stored);

      await widgets.load();

      expect(widgets.theme, WidgetTheme.material);
      expect(widgets.iconStyle, WidgetIconStyle.tinted);
      expect(widgets.border, WidgetBorder.accent);
      expect(widgets.captionShown, isFalse);
      expect(widgets.captionSize, WidgetCaptionSize.large);
      expect(widgets.loaded, isTrue, reason: 'which is what sync() gates on');
      expect(keptLines, isEmpty);
    });

    test('nothing stored is the documented default, not an error', () async {
      await widgets.load();

      expect(snapshot(), defaults);
      expect(keptLines, isEmpty);
    });

    test('a load notifies', () async {
      SharedPreferences.setMockInitialValues(stored);
      var notifications = 0;
      void count() => notifications++;
      widgets.addListener(count);
      addTearDown(() => widgets.removeListener(count));

      await widgets.load();

      expect(notifications, 1);
      expect(widgets.theme, WidgetTheme.material);
    });

    for (final bad in stored.keys) {
      test('a wrong-typed $bad costs that key and nothing else', () async {
        SharedPreferences.setMockInitialValues(<String, Object>{
          ...stored,
          bad: 99,
        });

        await widgets.load();

        final now = snapshot();
        final reverted = _widgetFieldFor(bad);
        for (final field in now.keys) {
          expect(
            now[field],
            field == reverted ? defaults[field] : isNot(defaults[field]),
            reason: '$field after a bad $bad',
          );
        }
        expect(widgets.loaded, isTrue, reason: 'one key, not the read');
        final kept = keptAbout('[HomeWidgetSettings]');
        expect(kept, hasLength(1));
        expect(kept.single, contains(bad));
      });
    }

    test('two wrong-typed keys are one entry that names both', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        ...stored,
        'home_widget.theme': 99,
        'home_widget.caption_size': 99,
      });

      await widgets.load();

      final kept = keptAbout('[HomeWidgetSettings]');
      expect(kept, hasLength(1));
      expect(kept.single, contains('ignored 2'));
      expect(
        kept.single,
        contains('home_widget.theme, home_widget.caption_size'),
      );
      expect(widgets.border, WidgetBorder.accent, reason: 'the rest landed');
    });

    test(
      'a store that will not open leaves the defaults and says so',
      () async {
        useUnopenablePrefs();

        await expectLater(widgets.load(), completes);

        expect(snapshot(), defaults);
        expect(widgets.loaded, isFalse);
        final kept = keptAbout('[HomeWidgetSettings] load failed');
        expect(kept, hasLength(1));
        expect(kept.single, contains('could not be opened'));
        // The entry goes through LogService.describe, so it carries whatever
        // stack the rejection had. Here that is the harness's: `flutter test`
        // runs inside a stack_trace chaining zone that supplies one even for a
        // PlatformException, which in the app arrives bare. What this pins is
        // that describe is called at all - swap it for a plain `$e` and the
        // trace disappears for the errors that do carry one.
        expect(kept.single, contains('\n'));
      },
    );

    // #124 guarded the three reads main() makes before runApp, so a store
    // that will not open no longer stops the app - which means this catch
    // is reachable in a running session, and a transient fault should heal
    // on the next read rather than pin the defaults for the process.
    test('a failed read is retried by the next caller', () async {
      useUnopenablePrefs();

      await widgets.load();
      expect(widgets.loaded, isFalse);

      SharedPreferences.setMockInitialValues(stored);
      await widgets.load();

      expect(widgets.theme, WidgetTheme.material);
      expect(widgets.loaded, isTrue);
    });

    test('reset puts every field back', () async {
      SharedPreferences.setMockInitialValues(stored);
      await widgets.load();
      expect(snapshot(), isNot(defaults));

      widgets.reset();

      expect(snapshot(), defaults);
      expect(widgets.loaded, isFalse);
    });

    // What each setter leaves in the store. Most push cases below read only
    // `pushed` and the look on screen, and neither says which key was written:
    // a setter that wrote its neighbour's key would pass them. All five rather
    // than one of each kind, because each setter spells its key by hand.
    //
    // `setCaptionShown` is also the only `setBool` of the five.
    test('every setter writes its own key', () async {
      SharedPreferences.setMockInitialValues(stored);
      await widgets.load();

      await widgets.setTheme(WidgetTheme.categories);
      await widgets.setIconStyle(WidgetIconStyle.plain);
      await widgets.setBorder(WidgetBorder.thin);
      await widgets.setCaptionShown(true);
      await widgets.setCaptionSize(WidgetCaptionSize.small);

      // Read through a fresh instance, so this is what the store holds and
      // not what the cache was told: _setValue fills the cache before it asks
      // the store, which is the whole reason a refused write is invisible.
      SharedPreferences.resetStatic();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('home_widget.theme'), 'categories');
      expect(prefs.getString('home_widget.icon_style'), 'plain');
      expect(prefs.getString('home_widget.border'), 'thin');
      expect(prefs.getBool('home_widget.caption'), isTrue);
      expect(prefs.getString('home_widget.caption_size'), 'small');
    });

    // What the native store is told. It is a second, durable copy that every
    // home-screen widget draws from, so pushing after a lost read replaces a
    // look the user chose with the initialisers - and keeps doing it, since
    // the bad preference persists. Both push sites have to decline.
    group('pushes to the native store', () {
      test('a good read is pushed', () async {
        SharedPreferences.setMockInitialValues(stored);

        await widgets.sync();

        expect(pushed, hasLength(1));
        expect(pushed.single['theme'], 'material');
      });

      // With a default changed on one side only, a widget placed before the
      // app's first start changes its look at that start. With a name on one
      // side only, that setting never reaches the launcher: `save` keeps the
      // old value for a name it is not sent, and drops one it does not know.
      test('nothing stored pushes what the native store ships with', () async {
        final kotlin = SourceCode(
          'android/app/src/main/kotlin/com/darkflippers/qunleashed/widget/'
          'WidgetSettings.kt',
        ).text;
        final shipped = RegExp(
          r'DEFAULT = WidgetSettings\((.*?)\)',
          dotAll: true,
        ).firstMatch(kotlin)![1]!;

        await widgets.sync();

        expect(pushed.single, {
          for (final m in RegExp(
            r'(\w+) = (?:"(\w+)"|(true|false))',
          ).allMatches(shipped))
            m[1]!: m[2] ?? (m[3] == 'true'),
        });
        expect(
          RegExp(r'map\["(\w+)"\]').allMatches(kotlin).map((m) => m[1]),
          unorderedEquals(pushed.single.keys),
        );
      });

      test('picking what is already set changes nothing', () async {
        SharedPreferences.setMockInitialValues(stored);
        await widgets.load();
        var notifications = 0;
        void count() => notifications++;
        widgets.addListener(count);
        addTearDown(() => widgets.removeListener(count));

        await widgets.setBorder(WidgetBorder.accent);

        expect(pushed, isEmpty);
        expect(notifications, 0);
      });

      test('a read that failed pushes nothing', () async {
        useUnopenablePrefs();

        await widgets.sync();

        expect(pushed, isEmpty);
        expect(widgets.loaded, isFalse);
      });

      test('a setter after a good read pushes the whole look', () async {
        SharedPreferences.setMockInitialValues(stored);
        await widgets.load();
        var notifications = 0;
        void count() => notifications++;
        widgets.addListener(count);
        addTearDown(() => widgets.removeListener(count));

        await widgets.setBorder(WidgetBorder.thin);

        expect(pushed, hasLength(1));
        expect(widgets.border, WidgetBorder.thin);
        expect(notifications, 1, reason: 'the page reads its state from here');
        // The whole map, by the names the native side reads. WidgetSettings.kt
        // takes each one as `map["iconStyle"] as? String ?: base.iconStyle`,
        // so a key spelled wrong in toMap() is read as absent and the
        // launcher silently keeps the look it already had. Asserting field by
        // field left `iconStyle` and `captionSize` unpinned.
        expect(pushed.single, {
          'theme': 'material',
          'iconStyle': 'tinted',
          'border': 'thin',
          'captionShown': false,
          'captionSize': 'large',
        });
      });

      // Each setting is stored after a wait, so the second one is picked while
      // the first is still being written. Neither may take the other back.
      test('two settings changed together both reach the launcher', () async {
        SharedPreferences.setMockInitialValues(stored);
        await widgets.load();

        await Future.wait([
          widgets.setBorder(WidgetBorder.thin),
          widgets.setCaptionShown(true),
        ]);

        expect(pushed, hasLength(2));
        expect(pushed.last, {
          'theme': 'material',
          'iconStyle': 'tinted',
          'border': 'thin',
          'captionShown': true,
          'captionSize': 'large',
        });
      });

      // The half that gating the push does not reach. A refused value stays on
      // screen on purpose, so a push made from the look on screen carried it
      // out with the *next* accepted setter - the launcher showing a look that
      // is on no disk, for sync() to take back at the next launch. Which is
      // #120, arriving one gesture later than the gate looks for.
      test('a refused write does not ride out on the next one', () async {
        // `border` differs from `stored` so that setBorder below is a change.
        final onDisk = <String, Object>{
          ...stored,
          'home_widget.border': 'none',
        };
        useRefusingPrefs(onDisk);
        await widgets.load();

        // Refused: the store answers false for everything.
        await widgets.setCaptionShown(true);
        // Accepted from here on, so the next setter does push.
        SharedPreferences.setMockInitialValues(onDisk);
        await widgets.setBorder(WidgetBorder.thin);

        expect(pushed, hasLength(1), reason: 'only the accepted one pushed');
        expect(pushed.single['border'], 'thin');
        expect(
          pushed.single['captionShown'],
          isFalse,
          reason: 'what the store holds, not the refused choice',
        );
        expect(
          widgets.captionShown,
          isTrue,
          reason: 'the control still stays where the user put it; #120',
        );

        await widgets.sync();
        expect(pushed, hasLength(2));
        expect(pushed.last['captionShown'], isFalse, reason: 'nor here');
      });

      // Read from the stored look, a control would not move when tapped: the
      // page is told before the write is answered, and never again after.
      test('a refused write leaves every control where it was put', () async {
        useRefusingPrefs(stored);
        await widgets.load();

        await widgets.setTheme(WidgetTheme.system);
        await widgets.setIconStyle(WidgetIconStyle.plain);
        await widgets.setBorder(WidgetBorder.thin);
        await widgets.setCaptionShown(true);
        await widgets.setCaptionSize(WidgetCaptionSize.small);

        expect(snapshot(), {
          'theme': WidgetTheme.system,
          'iconStyle': WidgetIconStyle.plain,
          'border': WidgetBorder.thin,
          'captionShown': true,
          'captionSize': WidgetCaptionSize.small,
        });
        expect(pushed, isEmpty);
      });

      // #120's claim, which the ordering alone never kept: a write the store
      // refuses must not redraw the home screen, because sync() would push
      // the stored look back at the next launch and undo it hours later.
      test('a write the store refuses pushes nothing and says so', () async {
        useRefusingPrefs(stored);
        await widgets.load();
        clearKeptLines();

        await widgets.setCaptionShown(true);

        expect(pushed, isEmpty);
        expect(
          keptLines.where((l) => l.contains('home_widget.caption')),
          isNotEmpty,
        );
        expect(
          widgets.captionShown,
          isTrue,
          reason: 'the control stays where the user put it; #120',
        );
      });

      // The control keeps the refused choice, so comparing with the look on
      // screen alone would make picking it again a no-op: one refusal would
      // lock the setting out for the session, and the user's only way back
      // would be picking another value and then this one.
      test('a refused write is retried when the user picks it again', () async {
        useRefusingPrefs(stored);
        await widgets.load();
        await widgets.setCaptionShown(true);
        expect(pushed, isEmpty, reason: 'refused, so nothing was pushed');

        // The store recovers, and the user taps the same option again.
        SharedPreferences.setMockInitialValues(stored);
        await widgets.setCaptionShown(true);

        expect(pushed, hasLength(1));
        expect(pushed.single['captionShown'], isTrue);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getBool('home_widget.caption'), isTrue);
      });

      // The other half of that comparison: what is stored is what the user
      // now asks for, and the control still has to move.
      test('going back after a refused write moves the control', () async {
        useRefusingPrefs(stored);
        await widgets.load();
        await widgets.setCaptionShown(true);

        SharedPreferences.setMockInitialValues(stored);
        await widgets.setCaptionShown(false);

        expect(widgets.captionShown, isFalse);
      });

      test(
        'a setter after a failed read changes nothing and says so',
        () async {
          useUnopenablePrefs();
          await widgets.load();
          clearKeptLines();

          await widgets.setTheme(WidgetTheme.material);

          expect(pushed, isEmpty);
          expect(widgets.theme, WidgetTheme.categories);
          expect(
            keptLines.where((l) => l.contains('not applied')),
            hasLength(1),
          );
        },
      );

      test(
        'picking what is already shown after a failed read is silent',
        () async {
          useUnopenablePrefs();
          await widgets.load();
          expect(widgets.loaded, isFalse);
          clearKeptLines();

          await widgets.setTheme(WidgetTheme.categories);

          expect(pushed, isEmpty);
          expect(keptLines, isEmpty);
        },
      );
    });
  });
}

/// Which snapshot field a preference key feeds, so the per-key cases can say
/// "this one reverted and the others did not".
String _mapFieldFor(String key) => switch (key) {
  'map.tiles.provider' => 'provider',
  'map.tiles.appearance' => 'appearance',
  'map.tiles.design.carto.light' => 'design',
  'map.tiles.key.stadia' => 'key',
  'map.tiles.custom.url' => 'customUrl',
  'map.tiles.custom.subdomains' => 'customSubdomains',
  'map.tiles.custom.max_zoom' => 'customMaxZoom',
  'map.tiles.retina' => 'retina',
  'map.follow.auto_center' => 'autoCenter',
  'map.follow.track_device' => 'trackDevice',
  _ => 'scanSubfolders',
};

String _widgetFieldFor(String key) => switch (key) {
  'home_widget.theme' => 'theme',
  'home_widget.icon_style' => 'iconStyle',
  'home_widget.border' => 'border',
  'home_widget.caption' => 'captionShown',
  _ => 'captionSize',
};
