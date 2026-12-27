import 'package:flipperlib/flipperlib.dart' hide File;
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/archive/category.dart';
import 'package:qunleashed/pages/archive/map/controller.dart';
import 'package:qunleashed/pages/archive/map/data/settings.dart';
import 'package:qunleashed/pages/archive/overview/controller.dart';
import 'package:qunleashed/services/archive/storage.dart';
import 'package:qunleashed/services/location/position_feed.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'archive_fakes.dart';
import 'card_flipper.dart';
import 'kept_lines.dart';

/// Captures in the folders a user made under `/ext/subghz/wardriving`.
///
/// Wardriving used to read two folders by name, its own and `autosaved`, and
/// Sub-GHz leaves the whole of `wardriving` out. A capture anywhere else was in
/// neither category, so it was never downloaded and never on the map. #780.
const _root = '/ext/subghz/wardriving';

const _captures = [
  '$_root/Trip/Day 2/two.sub',
  '$_root/Trip/one.sub',
  '$_root/autosaved/auto.sub',
  '$_root/manual.sub',
];

const _body = '''
Filetype: Flipper SubGhz Key File
Version: 1
Frequency: 433920000
Preset: FuriHalSubGhzPresetOok650Async
Lat: 1.500000
Lon: 2.500000
Protocol: Princeton
Bit: 24
Key: 00 00 00 00 00 12 34 56
''';

class _Card extends CardFlipper {
  _Card() : super({for (final path in _captures) path: _body});

  /// The folders asked for, in order.
  final listed = <String>[];

  @override
  List<Main> framesFor(Main request) {
    if (request.hasStorageListRequest()) {
      listed.add(request.storageListRequest.path);
    }
    return super.framesFor(request);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(recordKeptLines);

  useTempArchiveRoot('archive_wardriving_folders');
  late _Card client;
  late ArchiveStorage storage;
  late ArchiveController ctrl;

  setUp(() async {
    client = _Card();
    storage = await freshArchiveStorage();
    ctrl = ArchiveController(client: client, storage: storage);
    clearKeptLines();
    addTearDown(() async {
      ctrl.dispose();
      await client.close();
    });
  });

  /// The files the app has a copy of: a key that is only on the Flipper is not
  /// in the category's list.
  List<String> pathsOf(ArchiveCategory cat) =>
      [for (final k in ctrl.keysFor(cat)) k.remotePath]..sort();

  Future<List<String>> pinsOnTheMap() async {
    final map = MapToolController(
      client: client,
      positions: PositionFeed(),
      storage: storage,
    );
    addTearDown(map.dispose);
    await map.loadFiles();
    return [for (final pin in map.pins) pin.remotePath!]..sort();
  }

  test('a sync downloads every folder, and the map shows them', () async {
    await ctrl.initialize();
    await ctrl.syncCategory(ArchiveCategory.wardriving);

    expect(pathsOf(ArchiveCategory.wardriving), _captures);
    expect(await pinsOnTheMap(), _captures);
  });

  // The two categories' folders nest. A walk of Sub-GHz that went into this one
  // would take the captures over, and the map would have each pin twice.
  test('Sub-GHz still leaves them to wardriving', () async {
    client.files['/ext/subghz/gate.sub'] = _body;
    await ctrl.initialize();
    expect(client.listed.where((p) => p == '$_root/Trip'), hasLength(1));

    await ctrl.syncCategory(ArchiveCategory.subghz);

    expect(pathsOf(ArchiveCategory.subghz), ['/ext/subghz/gate.sub']);
    expect(client.listed.where((p) => p == '$_root/Trip'), hasLength(1));
  });

  // The card lists the name as it was written, and answers to it in any case.
  test('a folder written Wardriving is not in Sub-GHz as well', () async {
    client.files
      ..clear()
      ..['/ext/subghz/Wardriving/one.sub'] = _body;
    await ctrl.initialize();

    await ctrl.syncCategory(ArchiveCategory.subghz);
    await ctrl.syncCategory(ArchiveCategory.wardriving);

    expect(pathsOf(ArchiveCategory.subghz), isEmpty);
    expect(pathsOf(ArchiveCategory.wardriving), ['$_root/one.sub']);
  });

  // Only `/ext/subghz/wardriving` belongs to the other category. A folder of
  // that name anywhere else would be in neither.
  test('a folder called wardriving further down is in Sub-GHz', () async {
    const old = '/ext/subghz/Backup/wardriving/old.sub';
    client.files
      ..clear()
      ..[old] = _body;
    await ctrl.initialize();

    await ctrl.syncCategory(ArchiveCategory.subghz);

    expect(pathsOf(ArchiveCategory.subghz), [old]);
    expect(await pinsOnTheMap(), [old]);
  });

  test('with Subfolders off the map has only the top folder', () async {
    SharedPreferences.setMockInitialValues({});
    await ctrl.initialize();
    await ctrl.syncCategory(ArchiveCategory.wardriving);

    await MapSettings.instance.setScanSubfolders(false);
    addTearDown(() => MapSettings.instance.setScanSubfolders(true));

    expect(await pinsOnTheMap(), ['$_root/manual.sub']);
  });

  test('a folder that could not be read keeps its captures', () async {
    await ctrl.initialize();
    await ctrl.syncCategory(ArchiveCategory.wardriving);
    client.silent.add('$_root/Trip');

    await ctrl.syncCategory(ArchiveCategory.wardriving);

    expect(pathsOf(ArchiveCategory.wardriving), _captures);
    expect(ctrl.deletedKeys(), isEmpty);
    expect(
      keptAbout('wardriving: 1 folder(s) could not be listed'),
      hasLength(1),
    );
  });
}
