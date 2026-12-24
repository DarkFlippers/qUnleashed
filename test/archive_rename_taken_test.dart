// A rename or a duplicate in the Archive never replaces another key. #725
//
// Each is made twice, on this computer and on the Flipper, and without a check
// either one would replace a file that has the new name. Each case here ends in
// what is left in both places.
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

  /// Whether it comes back as soon as something has seen it gone.
  bool returns = false;

  @override
  bool get isConnected {
    final now = connected;
    connected |= returns;
    return now;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useTempArchiveRoot('archive_rename_taken');
  late _Card card;
  late io.Directory copies;
  late ArchiveStorage storage;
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

  /// Opens the Archive on what the disk and the card hold.
  Future<void> start() async {
    ctrl = ArchiveController(client: card, storage: storage);
    addTearDown(ctrl.dispose);
    await ctrl.initialize();
  }

  setUp(() async {
    card = _Card({
      '/ext/nfc/gate.nfc': 'gate',
      '/ext/nfc/Office.nfc': 'office',
    });
    storage = await freshArchiveStorage();
    copies = storage.categoryDir(archiveTestDevice, ArchiveCategory.nfc)
      ..createSync(recursive: true);
    copy('gate.nfc').writeAsStringSync('gate');
    copy('Office.nfc').writeAsStringSync('office');
    addTearDown(card.close);
    await start();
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
    test('a key is not renamed to "$name", which another has', () async {
      expect(ctrl.isNameTaken(key('gate'), name), isTrue);
      await refused(name);
      expect(ctrl.lastFailure, l10nGlobal.fmConflictRenameTaken);
    });
  }

  test('nor to a file that came to the Flipper since the sync', () async {
    card.files['/ext/nfc/New.nfc'] = 'new';
    await refused('new');
    expect(ctrl.lastFailure, l10nGlobal.fmConflictRenameTaken);
  });

  test('nor to a file that came to this computer since', () async {
    copy('new.nfc').writeAsStringSync('new');
    await refused('new');
    expect(ctrl.lastFailure, l10nGlobal.fmConflictRenameTaken);
  });

  test('nor when the Flipper does not say what it has', () async {
    card.silent.add('/ext/nfc/new.nfc');
    await refused('new');
    expect(ctrl.lastFailure, contains('no answer about'));
  });

  for (final name in ['new', 'Gate']) {
    test('a key is renamed to "$name", which is free, twice', () async {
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

  test('a key keeps its name here when the Flipper refuses', () async {
    card.busy = true;
    await refused('new');
    expect(ctrl.lastFailure, contains('busy'));
  });

  // Nothing on this computer or in reach says so, only the last sync does.
  test('a key is not renamed to one only on the Flipper', () async {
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

  // It was not asked about the name, so it gets no file of that name either.
  test(
    'a duplicate stays here when the Flipper comes back meanwhile',
    () async {
      card
        ..files['/ext/nfc/gate 1.nfc'] = 'new'
        ..connected = false
        ..returns = true;
      final before = {...card.files};
      await ctrl.duplicateKey(key('gate'));

      expect(card.isConnected, isTrue, reason: 'premise: it came back');
      expect(card.files, before);
      expect(local(), containsPair('gate 1.nfc', 'gate'));
    },
  );

  group('a key the Flipper is not known to have', () {
    // As when the app is opened before the Flipper connects.
    setUp(() async {
      card
        ..connected = false
        ..files.remove('/ext/nfc/gate.nfc');
      await start();
      card.connected = true;
      expect(key('gate').onDevice, isFalse, reason: 'premise: only here');
    });

    test('is renamed here alone', () async {
      await ctrl.renameKey(key('gate'), 'new');

      expect(ctrl.lastFailure, isNull);
      expect(card.renames, isEmpty);
      expect(local(), {'new.nfc': 'gate', 'Office.nfc': 'office'});
    });

    // The next sync would write that file over the copy.
    test('is not renamed to a file the Flipper has', () async {
      card.files['/ext/nfc/new.nfc'] = 'new';
      await refused('new');
      expect(ctrl.lastFailure, l10nGlobal.fmConflictRenameTaken);
    });
  });

  test('a key in a folder can have the name of one outside it', () async {
    final work = io.Directory('${copies.path}${io.Platform.pathSeparator}work')
      ..createSync();
    io.File('${work.path}${io.Platform.pathSeparator}home.nfc')
        .writeAsStringSync('home');
    card.files['/ext/nfc/work/home.nfc'] = 'home';
    await start();
    await ctrl.renameKey(key('home'), 'Office');

    expect(ctrl.lastFailure, isNull);
    expect(card.renames, ['/ext/nfc/work/home.nfc > /ext/nfc/work/Office.nfc']);
    expect(work.listSync().single.path, endsWith('Office.nfc'));
  });

  test('with no Flipper, only the copy is renamed', () async {
    card
      ..connected = false
      ..silent.add('/ext/nfc/new.nfc');
    await ctrl.renameKey(key('gate'), 'new');

    expect(ctrl.lastFailure, isNull);
    expect(card.renames, isEmpty);
    expect(local(), {'new.nfc': 'gate', 'Office.nfc': 'office'});
  });
}
