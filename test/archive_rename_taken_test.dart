// A rename or a duplicate in the Archive never replaces another key. #725
//
// Each is made twice, as the copy on this computer and as the file on the
// Flipper, and either replaces a file that has the new name. Each case here
// ends in what is left in both places.
import 'dart:io' as io;

import 'package:flipperlib/flipperlib.dart' show Main;
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/archive/category.dart';
import 'package:qunleashed/components/archive/models/key.dart';
import 'package:qunleashed/pages/archive/overview/controller.dart';
import 'package:qunleashed/services/archive/storage.dart';
import 'package:qunleashed/services/localization/l10n.dart';

import 'archive_fakes.dart';
import 'card_flipper.dart';

class _Card extends CardFlipper {
  _Card(super.files);

  bool connected = true;

  /// Whether it refuses every rename.
  bool busy = false;

  @override
  List<Main> framesFor(Main request) {
    if (busy && request.hasStorageRenameRequest()) throw StateError('busy');
    return super.framesFor(request);
  }

  @override
  bool get isConnected => connected;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useTempArchiveRoot('archive_rename_taken');
  late _Card card;
  late io.Directory copies;
  late ArchiveController ctrl;

  io.File copy(String name) =>
      io.File('${copies.path}${io.Platform.pathSeparator}$name');

  /// What the copies on this computer hold, by name.
  Map<String, String> local() => {
    for (final file in copies.listSync().whereType<io.File>())
      file.uri.pathSegments.last: file.readAsStringSync(),
  };

  ArchiveKey key(String name) =>
      ctrl.keysFor(ArchiveCategory.nfc).firstWhere((k) => k.name == name);

  setUp(() async {
    card = _Card({
      '/ext/nfc/gate.nfc': 'gate',
      '/ext/nfc/Office.nfc': 'office',
    });
    final storage = ArchiveStorage();
    await storage.resolveRootDir();
    final device = storage.deviceDir(archiveTestDevice);
    if (device.existsSync()) device.deleteSync(recursive: true);
    await storage.writeLastDeviceName(archiveTestDevice);
    copies = storage.categoryDir(archiveTestDevice, ArchiveCategory.nfc)
      ..createSync(recursive: true);
    copy('gate.nfc').writeAsStringSync('gate');
    copy('Office.nfc').writeAsStringSync('office');
    ctrl = ArchiveController(client: card, storage: storage);
    addTearDown(() async {
      ctrl.dispose();
      await card.close();
    });
    await ctrl.initialize();
    expect(key('gate').onDevice, isTrue, reason: 'premise: on both');
  });

  /// Tries to call `gate` [name], and expects that nothing came of it.
  Future<void> refused(String name) async {
    final (before, copied) = ({...card.files}, local());
    await ctrl.renameKey(key('gate'), name);

    expect(card.files, before);
    expect(local(), copied);
    expect(key('gate').fileName, 'gate.nfc');
  }

  for (final name in ['Office', 'office', ' Office ']) {
    test('not to "$name", the name of another key', () async {
      expect(ctrl.isNameTaken(key('gate'), name), isTrue);
      await refused(name);
      expect(ctrl.lastFailure, l10nGlobal.fmConflictRenameTaken);
    });
  }

  test('not to the name of a file that came to the Flipper since', () async {
    card.files['/ext/nfc/New.nfc'] = 'new';
    await refused('new');
    expect(ctrl.lastFailure, l10nGlobal.fmConflictRenameTaken);
  });

  test('not to the name of a file that came to this computer since', () async {
    copy('new.nfc').writeAsStringSync('new');
    await refused('new');
    expect(ctrl.lastFailure, l10nGlobal.fmConflictRenameTaken);
  });

  test('not when the Flipper does not say what it has', () async {
    card.silent.add('/ext/nfc/new.nfc');
    await refused('new');
    expect(ctrl.lastFailure, contains('no answer about'));
  });

  for (final name in ['new', 'Gate']) {
    test('to "$name", which is free, in both places', () async {
      expect(ctrl.isNameTaken(key('gate'), name), isFalse);
      await ctrl.renameKey(key('gate'), name);

      expect(ctrl.lastFailure, isNull);
      expect(card.files, {
        '/ext/nfc/$name.nfc': 'gate',
        '/ext/nfc/Office.nfc': 'office',
      });
      expect(local(), {'$name.nfc': 'gate', 'Office.nfc': 'office'});
      expect(key(name).onDevice, isTrue);
    });
  }

  test('in neither place when the Flipper does not do it', () async {
    card.busy = true;
    await refused('new');
    expect(ctrl.lastFailure, contains('busy'));
  });

  // Nothing on this computer or in reach says so, only the last sync does.
  test('not to the name of a key that is only on the Flipper', () async {
    copy('Office.nfc').deleteSync();
    await ctrl.refresh();
    card.connected = false;
    await refused('office');
    expect(ctrl.lastFailure, l10nGlobal.fmConflictRenameTaken);
  });

  for (final (where, put) in <(String, Future<void> Function())>[
    ('another key', () => ctrl.renameKey(key('Office'), 'GATE 1')),
    (
      'a new file on the Flipper',
      () async => card.files['/ext/nfc/GATE 1.nfc'] = 'new',
    ),
    (
      'a new file on this computer',
      () async => copy('gate 1.nfc').writeAsStringSync('new'),
    ),
  ]) {
    test('a duplicate takes no name of $where', () async {
      await put();
      final (before, copied) = ({...card.files}, local());
      await ctrl.duplicateKey(key('gate'));

      expect(ctrl.lastFailure, isNull);
      expect(card.files, {...before, '/ext/nfc/gate 2.nfc': 'gate'});
      expect(local(), {...copied, 'gate 2.nfc': 'gate'});
    });
  }

  test('a duplicate is not made when the Flipper does not say', () async {
    card.silent.add('/ext/nfc/gate 1.nfc');
    final (before, copied) = ({...card.files}, local());
    await ctrl.duplicateKey(key('gate'));

    expect(card.files, before);
    expect(local(), copied);
    expect(ctrl.lastFailure, contains('no answer about'));
  });

  test('with no Flipper, only the copy', () async {
    card
      ..connected = false
      ..silent.add('/ext/nfc/new.nfc');
    await ctrl.renameKey(key('gate'), 'new');

    expect(ctrl.lastFailure, isNull);
    expect(card.renames, isEmpty);
    expect(local(), {'new.nfc': 'gate', 'Office.nfc': 'office'});
  });
}
