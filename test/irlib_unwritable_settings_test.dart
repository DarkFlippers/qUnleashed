// The infrared library on a device where its own files are out of reach.
//
// Opening it used to store where the library is, before the listing and with
// nothing around it: a refusal left the page saying "empty folder", and the
// settings dialog with its Save button off for good. #224
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/infrared/controller.dart';
import 'package:qunleashed/pages/tools/infrared/local_repo.dart';
import 'package:qunleashed/services/logging.dart';
import 'package:qunleashed/services/storage/paths.dart';

import 'documents_root_fakes.dart';
import 'fake_app_client.dart';
import 'kept_lines.dart';

final String sep = Platform.pathSeparator;

void main() {
  late Directory base;
  late IrLibController controller;

  // One folder for every case, because the settings remember where their file
  // is for as long as the app runs.
  setUpAll(
    () => base = Directory.systemTemp.createTempSync('irlib_unwritable'),
  );
  tearDownAll(() => base.deleteSync(recursive: true));

  setUp(() async {
    recordKeptLines();
    debugUseDocumentsRoot(base);
    addTearDown(() => debugUseDocumentsRoot(null));
    IrLibLocalRepo.debugUseRoot(null);
    addTearDown(() => IrLibLocalRepo.debugUseRoot(null));
    // A folder where the file belongs, which no system lets a file replace.
    final settings = await irLibSettingsFile();
    Directory(settings.path).createSync(recursive: true);
    final library = await irLibRepositoryDirectory();
    Directory('${library.path}${sep}TVs').createSync(recursive: true);

    final client = FakeAppClient()..connected = false;
    addTearDown(client.close);
    controller = IrLibController(client: client);
    addTearDown(controller.dispose);
  });

  /// Has the app's folders sit inside something that is a file.
  void putFoldersOutOfReach() =>
      debugUseDocumentsRoot(blockedUnder(base, 'file'));

  test('is listed when its settings cannot be written', () async {
    await controller.initialize();

    expect(controller.error, isNull);
    expect(controller.entries.map((e) => e.name), ['TVs']);
    expect(keptLines, isEmpty);
  });

  test('is opened with a changed setting that cannot be kept', () async {
    await controller.initialize();
    expect(controller.settingsKept, isTrue);

    await controller.updateSettings(
      controller.settings.copyWith(branch: 'other'),
    );

    expect(controller.settingsKept, isFalse);
    expect(controller.lastFailure, isNotEmpty);
    expect(keptLevels, [KeptLevel.warning]);
    expect(keptLines.single, contains('the settings were not saved'));
    expect(controller.settings.branch, 'other');
    expect(controller.entries.map((e) => e.name), ['TVs']);
  });

  // The one online is asked for then. Here that ends in an error, because the
  // test binding answers every request with one - but it is an error on screen,
  // with a Retry, and not a folder that looks empty.
  test('is looked for online when its folder cannot be reached', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    putFoldersOutOfReach();

    await controller.initialize();

    expect(controller.localAvailable, isFalse);
    expect(controller.error, contains('api.github.com'));
    expect(keptAbout('could not look for a library here'), hasLength(1));
  });

  // Storage refused at launch and given since, as on Android: the repair that
  // failed then used to be the answer until the next start, over a library that
  // had been downloaded in between.
  test('is found once its folder can be reached after all', () async {
    putFoldersOutOfReach();
    await expectLater(IrLibLocalRepo.recoverStranded(), throwsA(anything));
    debugUseDocumentsRoot(base);

    await controller.initialize();

    expect(controller.localAvailable, isTrue);
    expect(controller.entries.map((e) => e.name), ['TVs']);
    expect(keptAbout('repairing the library'), isEmpty);
  });
}
