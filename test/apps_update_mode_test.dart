import 'dart:async';

import 'package:flipperlib/flipperlib.dart' hide DateTime, File;
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/apps/data/apps_backend.dart';
import 'package:qunleashed/pages/apps/data/atp/atp_source.dart';
import 'package:qunleashed/pages/apps/data/catalog_api.dart';
import 'package:qunleashed/pages/apps/data/catalog_context.dart';
import 'package:qunleashed/pages/apps/data/catalog_mode.dart';
import 'package:qunleashed/pages/apps/data/manifest_registry.dart';
import 'package:qunleashed/pages/apps/data/models/card.dart';
import 'package:qunleashed/pages/apps/data/update_registry.dart';
import 'package:qunleashed/services/assembler/controller.dart';
import 'package:qunleashed/services/storage/paths.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'archive_fakes.dart';
import 'install_engine_fakes.dart';
import 'ufbt_status_fixture.dart';

/// The mode decides which versions the catalogue offers and whether an app
/// built for another firmware counts as outdated. A check made before it was
/// known answered for the wrong one, and nothing took that answer back. #801
///
/// One app here comes from All-the-plugins. It is the newest version there is,
/// built for a firmware older than the Flipper's, and the pack has it for the
/// Flipper's: outdated in [CatalogMode.normal], and fine where apps are built
/// from source. The other is from the catalogue, which has nothing newer.
class _Flipper with FlipperRpcFake, ArchiveRpcFake {
  bool connected = true;
  String major = '89';

  /// Moves on when another Flipper takes the place of this one.
  int revision = 0;

  /// How often it was asked what is installed.
  int listings = 0;

  /// Holds a read of what is installed.
  Completer<void>? holdsName;

  @override
  bool get isConnected => connected;

  @override
  bool get isRpcReady => connected;

  @override
  String? get scopedDeviceId => archiveTestDevice;

  @override
  DeviceToken get deviceToken => _Token(this, revision);

  @override
  Future<String> awaitName() async {
    await holdsName?.future;
    return archiveTestDevice;
  }

  @override
  Future<Map<String, String>> awaitDeviceInfo() async {
    if (!connected) throw StateError('no link');
    return {
      'hardware_target': '7',
      'firmware_api_major': major,
      'firmware_api_minor': '0',
    };
  }

  @override
  List<Main> framesFor(Main request) {
    if (!connected) throw StateError('no link');
    if (request.hasStorageListRequest()) {
      listings++;
      return [
        listingOf({
          kManifestsRoot: [tag('mine.fim'), tag('theirs.fim')],
        }, request.storageListRequest.path),
      ];
    }
    if (request.hasStorageReadRequest()) {
      final theirs = request.storageReadRequest.path.endsWith('theirs.fim');
      return [
        theirs
            ? packManifest('theirs', uid: 'theirs', build: 'newest')
            : packManifest('mine', build: 'newest', api: '88.0'),
      ];
    }
    return const [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Token implements DeviceToken {
  _Token(this._flipper, this._revision);

  final _Flipper _flipper;
  final int _revision;

  @override
  bool get isCurrent => _flipper.revision == _revision;

  @override
  bool get isStale => !isCurrent;

  @override
  bool operator ==(Object other) =>
      other is _Token && other._revision == _revision;

  @override
  int get hashCode => _revision;
}

class _Api extends AppsCatalogApi {
  bool refuses = false;

  /// Holds the answer to what is installed, or to what there are builds for.
  Completer<void>? holdsApps, holdsSdks;

  /// The firmware API each request for the installed apps had in it.
  final List<String?> asked = [];
  int askedSdks = 0;

  @override
  Future<List<AppCard>> fetchAppsByUids(
    List<String> uids, {
    AppsSort sortBy = AppsSort.newUpdates,
  }) async {
    asked.add(api);
    if (refuses) throw StateError('no answer');
    await holdsApps?.future;
    return const [];
  }

  @override
  Future<List<AppSdk>> fetchSdks() async {
    askedSdks++;
    await holdsSdks?.future;
    return const [
      AppSdk(
        id: '',
        name: '',
        target: 'f7',
        api: '88.0',
        isLatestRelease: true,
      ),
    ];
  }
}

/// Leaves it to the test to say what the mode comes out as.
class _Catalog extends CatalogContext {
  _Catalog({required super.client, required super.api});

  int resolutions = 0;

  @override
  Future<void> resolveMode({bool force = false}) {
    resolutions++;
    return ensureDeviceFilters();
  }
}

class _Backend extends AppsBackend {
  _Backend({required super.client, required this.fakeMode});

  final bool fakeMode;
  final _Api _api = _Api();
  late final CatalogContext _catalog = fakeMode
      ? _Catalog(client: client, api: api)
      : CatalogContext(client: client, api: api);

  @override
  _Api get api => _api;

  @override
  CatalogContext get catalog => _catalog;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useTempArchiveRoot('apps_update_mode');

  late _Flipper client;
  late _Backend backend;
  late UpdateRegistry updates;

  ManifestRegistry manifests() => backend.manifests;

  Future<void> start({required bool fakeMode}) async {
    SharedPreferences.setMockInitialValues({'apps_catalog_mode': 'catalog'});
    AssemblerController.instance.readStatus = ufbtStatus;
    AtpSource.debugFetchReleaseIndex = () async => '''
[89.0 f7 v1]
base:https://example.invalid/base.tgz
mine:1.0:Tools:base:10:newest::The mine app
''';
    addTearDown(() => AtpSource.debugFetchReleaseIndex = null);
    await AtpSource.instance.ensureLoaded();
    final known = await installedCatalogFile(archiveTestDevice);
    if (known.existsSync()) known.deleteSync();

    client = _Flipper();
    addTearDown(client.close);
    backend = _Backend(client: client, fakeMode: fakeMode);
    updates = backend.updates;
  }

  Future<void> reaches(bool Function() what, String reason) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (!what()) {
      if (DateTime.now().isAfter(deadline)) fail('never: $reason');
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  /// Lets a check that began by itself come to its end.
  Future<void> settle() async {
    await pumpEventQueue();
    await reaches(() => !updates.loading, 'the check ends');
  }

  Future<void> drop() async {
    client.connected = false;
    client.announceLink();
    await pumpEventQueue();
  }

  Future<void> comeBack() async {
    client.connected = true;
    client.announceLink();
    await pumpEventQueue();
  }

  group('a check for updates', () {
    void modeIs(CatalogMode mode) => backend.mode.value = mode;

    Future<void> checkIn(CatalogMode mode) async {
      modeIs(mode);
      await updates.refresh();
      await settle();
    }

    setUp(() => start(fakeMode: true));

    test('has another answer in another mode', () async {
      await checkIn(CatalogMode.normal);
      expect(updates.updatableAliases, {'mine'});

      await checkIn(CatalogMode.sourceBuild);
      expect(updates.updatableAliases, isEmpty);
    });

    test('waits until the mode is known', () async {
      final check = updates.refresh();
      await pumpEventQueue();
      expect(updates.loading, isTrue);
      expect(manifests().loaded, isFalse);
      expect(
        (backend.catalog as _Catalog).resolutions,
        1,
        reason: 'or nobody would find it out',
      );

      modeIs(CatalogMode.sourceBuild);
      await check;

      expect(updates.checked, isTrue);
      expect(updates.updatableAliases, isEmpty);
    });

    test('asks nobody when there is no catalogue to ask', () async {
      final check = updates.refresh();
      await pumpEventQueue();
      modeIs(CatalogMode.managerOnly);
      await check;

      expect(backend.api.asked, isEmpty);
      expect(updates.checked, isFalse);
      expect(updates.failed, isFalse);
      expect(updates.loading, isFalse);
    });

    // Reading the installed apps again marked every one of them.
    test('takes its updates back when the catalogue goes', () async {
      await checkIn(CatalogMode.normal);
      expect(updates.count, 1);

      modeIs(CatalogMode.resolving);
      modeIs(CatalogMode.managerOnly);
      await settle();
      expect(updates.count, 0);
      expect(updates.checked, isFalse);

      await manifests().refresh(force: true);
      expect(updates.count, 0);

      modeIs(CatalogMode.normal);
      await settle();
      expect(updates.count, 1, reason: 'and brings them when it is back');
    });

    test('is made again for another mode', () async {
      await checkIn(CatalogMode.normal);

      modeIs(CatalogMode.resolving);
      expect(updates.count, 1, reason: 'it may come out the same');
      modeIs(CatalogMode.sourceBuild);
      await settle();

      expect(updates.checked, isTrue);
      expect(updates.count, 0);
    });

    test('is not made again for the same one', () async {
      await checkIn(CatalogMode.normal);

      modeIs(CatalogMode.resolving);
      modeIs(CatalogMode.normal);
      await settle();

      expect(updates.checked, isTrue);
      expect(backend.api.asked, hasLength(1));
    });

    test('does not begin while nobody asked for one', () async {
      modeIs(CatalogMode.normal);
      modeIs(CatalogMode.sourceBuild);

      expect(updates.loading, isFalse);
    });

    // Its updates would be put on the other one.
    group('says nothing about another Flipper', () {
      /// The library tells of one that is only being connected as of a dropped
      /// link, and of one that was connected all along as of a change.
      Future<void> another({required bool connectedAllAlong}) async {
        client.revision++;
        if (connectedAllAlong) {
          updates.handleDeviceChange();
        } else {
          await drop();
          expect(updates.count, 0);
          expect(updates.failed, isFalse);
          await comeBack();
        }
        expect(updates.count, 0);
        expect(updates.failed, isFalse);
      }

      for (final all in [true, false]) {
        final how = all ? 'connected all along' : 'that is being connected';

        test('$how, and is made for it', () async {
          await checkIn(CatalogMode.normal);
          expect(updates.count, 1);

          await another(connectedAllAlong: all);
          expect(updates.cardForUid('${kAtpUidPrefix}mine'), isNull);

          modeIs(CatalogMode.resolving);
          modeIs(CatalogMode.normal);
          await settle();
          expect(updates.checked, isTrue);
          expect(updates.count, 1);
          expect(backend.api.asked, hasLength(2));
        });

        test('$how, nor that it failed', () async {
          backend.api.refuses = true;
          await checkIn(CatalogMode.normal);
          expect(updates.failed, isTrue);

          await another(connectedAllAlong: all);
        });

        test('$how, when it is asked meanwhile', () async {
          modeIs(CatalogMode.normal);
          backend.api.holdsApps = Completer();
          final check = updates.refresh();
          await reaches(() => backend.api.asked.isNotEmpty, 'the question');

          await another(connectedAllAlong: all);
          modeIs(CatalogMode.resolving);
          backend.api.holdsApps!.complete();
          await pumpEventQueue();
          expect(updates.checked, isFalse);

          modeIs(CatalogMode.normal);
          await check;
          await settle();
          expect(updates.checked, isTrue);
          expect(backend.api.asked, hasLength(2));
        });
      }
    });

    // The rest of it would be asked of one Flipper and noted for another.
    test('ends with the Flipper it began on', () async {
      modeIs(CatalogMode.normal);
      client.holdsName = Completer();
      final check = updates.refresh(force: true);
      await pumpEventQueue();

      client.revision++;
      manifests().handleDeviceChange();
      updates.handleDeviceChange();
      modeIs(CatalogMode.resolving);
      client.holdsName!.complete();
      await pumpEventQueue();
      expect(client.listings, 0);

      modeIs(CatalogMode.normal);
      await check;
      await settle();
      expect(updates.checked, isTrue, reason: 'and is made for the other one');
    });

    // It was asked for the versions the old mode offers.
    test('does not answer for a mode that is over', () async {
      modeIs(CatalogMode.normal);
      client.holdsName = Completer();
      final check = updates.refresh();
      await pumpEventQueue();
      modeIs(CatalogMode.sourceBuild);

      final answers = [updates.checked];
      updates.addListener(() {
        if (answers.last != updates.checked) answers.add(updates.checked);
      });
      client.holdsName!.complete();
      await check;
      await settle();

      expect(answers, [false, true], reason: 'and only the new one is taken');
    });

    test('answers when the mode comes out the same', () async {
      modeIs(CatalogMode.normal);
      backend.api.holdsApps = Completer();
      final check = updates.refresh();
      await reaches(() => backend.api.asked.isNotEmpty, 'the catalogue asked');
      modeIs(CatalogMode.resolving);
      backend.api.holdsApps!.complete();
      await reaches(
        () => (backend.catalog as _Catalog).resolutions == 1,
        'it waits for the mode',
      );
      expect(updates.checked, isFalse);

      modeIs(CatalogMode.normal);
      await check;

      expect(updates.checked, isTrue);
      expect(updates.count, 1);
      expect(backend.api.asked, hasLength(1));
    });

    test('that fails leaves no list of the old mode', () async {
      await checkIn(CatalogMode.normal);
      expect(updates.count, 1);

      backend.api.refuses = true;
      modeIs(CatalogMode.sourceBuild);
      await settle();

      expect(updates.failed, isTrue);
      expect(updates.count, 0);
    });

    // The Flipper does not say what it runs, and would be asked without end.
    test('that fails is not made again by itself', () async {
      await checkIn(CatalogMode.normal);
      backend.catalog.resetDeviceState();
      client.major = '';
      await updates.refresh();

      expect(updates.failed, isTrue);
      expect(updates.loading, isFalse);
    });

    // The link takes the firmware and the mode with it, and a list judged
    // without them has other apps in it.
    test('keeps its answer when the link comes back', () async {
      for (final (mode, count) in [
        (CatalogMode.normal, 1),
        (CatalogMode.sourceBuild, 0),
      ]) {
        await checkIn(mode);
        final asked = backend.api.asked.length;

        await drop();
        expect(updates.count, count);
        expect(updates.checked, isFalse);

        await comeBack();
        await manifests().refresh(force: true);
        expect(updates.count, count);

        modeIs(mode);
        expect(updates.loading, isFalse);
        expect(updates.count, count);
        expect(backend.api.asked, hasLength(asked));
      }
    });

    test('is made again for another firmware', () async {
      await checkIn(CatalogMode.normal);
      expect(updates.count, 1);

      await drop();
      client.major = '88';
      await comeBack();
      modeIs(CatalogMode.normal);
      await settle();

      expect(updates.checked, isTrue);
      expect(updates.count, 0);
    });

    // An empty list without a word reads as "everything is up to date".
    group('cut short by a dropped link is made once it is back', () {
      Future<void> back() async {
        await comeBack();
        modeIs(CatalogMode.normal);
        await settle();

        expect(updates.checked, isTrue);
        expect(updates.count, 1);
        expect(backend.api.asked, everyElement('89.0'));
      }

      test('while it waited for the mode', () async {
        final check = updates.refresh();
        await pumpEventQueue();
        await drop();
        await check;
        expect(updates.loading, isFalse);
        expect(updates.failed, isFalse, reason: 'nobody was asked');

        await back();
      });

      test('while it read the installed apps', () async {
        modeIs(CatalogMode.normal);
        client.holdsName = Completer();
        final check = updates.refresh();
        await pumpEventQueue();
        await drop();
        client.holdsName!.complete();
        await check;

        await back();
      });

      // The list from before is still there, and would be asked about without
      // the firmware in the request.
      test('while it read them again', () async {
        await checkIn(CatalogMode.normal);
        client.holdsName = Completer();
        final check = updates.refresh(force: true);
        await pumpEventQueue();
        await drop();
        client.holdsName!.complete();
        await check;

        await back();
      });

      test('while the catalogue was asked', () async {
        modeIs(CatalogMode.normal);
        backend.api.holdsApps = Completer();
        final check = updates.refresh();
        await reaches(() => backend.api.asked.isNotEmpty, 'the question');
        await drop();
        backend.api.holdsApps!.complete();
        await check;

        await back();
      });
    });
  });

  // The Flipper runs a firmware the catalogue has no builds for, and the last
  // one it has is the nearest.
  group('the mode comes out right when the link', () {
    setUp(() async {
      await start(fakeMode: false);
      backend.api.holdsSdks = Completer();
    });

    Future<void> begins() async {
      client.announceLink();
      await pumpEventQueue();
      expect(backend.api.askedSdks, 1);
    }

    Future<void> comesOutRight() async {
      await reaches(
        () => backend.mode.value == CatalogMode.nearestApi,
        'the mode is right',
      );
      expect(backend.catalog.resolvedForDeviceId, archiveTestDevice);
      await updates.refresh();
      expect(updates.checked, isTrue);
      expect(updates.count, 0);
    }

    test('drops and is back before the end', () async {
      await begins();
      await drop();
      await comeBack();
      expect(backend.mode.value, CatalogMode.resolving);
      backend.api.holdsSdks!.complete();

      await comesOutRight();
    });

    test('drops and is back after it', () async {
      await begins();
      await drop();
      backend.api.holdsSdks!.complete();
      await pumpEventQueue();
      expect(backend.api.askedSdks, 1, reason: 'not while there is no link');
      await comeBack();

      await comesOutRight();
    });

    // A page opened meanwhile begins to work it out.
    test('comes up only after the beginning', () async {
      client.connected = false;
      final pass = backend.resolveMode();
      await pumpEventQueue();
      expect(backend.api.askedSdks, 1);
      await comeBack();
      backend.api.holdsSdks!.complete();
      await pass;

      await comesOutRight();
    });
  });
}
