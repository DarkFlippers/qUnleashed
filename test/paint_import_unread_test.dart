import 'dart:io' as io;

import 'package:flipperlib/flipperlib.dart' show FlipperRequestPriority, Main;
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/paint/manager/controller.dart';
import 'package:qunleashed/pages/tools/paint/virtual_display_session.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/storage/paths.dart';

import 'archive_fakes.dart' show LinkDropped;
import 'card_flipper.dart';
import 'kept_lines.dart';

const String _manifest = '/ext/dolphin/manifest.txt';
const String _cat = '/ext/dolphin/L1_Cat';
const String _dog = '/ext/dolphin/L1_Dog';

/// Loses the link when the files in [_cat] are asked for, and answers nothing
/// after that until somebody has waited for the link to come [back].
class _DroppingFlipper extends CardFlipper {
  _DroppingFlipper(super.files, {required this.back});

  final bool back;
  bool _dropped = false;
  bool _down = false;

  @override
  List<Main> framesFor(Main request) {
    if (request.storageListRequest.path == _cat && !_dropped) {
      _dropped = _down = true;
    }
    if (_down) throw LinkDropped();
    return super.framesFor(request);
  }

  @override
  Future<bool> waitForRpcSession(Duration timeout) async {
    if (back) _down = false;
    return back;
  }
}

/// Counts what is asked outside of a background task. Only inside one does a
/// request stay with its Flipper when the user connects a second.
class _BindingFlipper extends CardFlipper {
  _BindingFlipper(super.files);

  bool _bound = false;
  int asked = 0;
  int unbound = 0;

  @override
  Future<T> runTask<T>(
    FlipperRequestPriority priority,
    Future<T> Function() body,
  ) async {
    _bound = priority == FlipperRequestPriority.background;
    try {
      return await body();
    } finally {
      _bound = false;
    }
  }

  @override
  List<Main> framesFor(Main request) {
    asked++;
    if (!_bound) unbound++;
    return super.framesFor(request);
  }
}

/// What an import says about animation folders it could not read. Zero files
/// transferred makes the page say that everything matches already, so a folder
/// nobody could look into must not end as zero.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late io.Directory root;
  late CardFlipper client;
  late ProjectManagerController ctrl;

  Map<String, String> card() => {
    _manifest: 'a manifest',
    '$_cat/meta.txt': 'a cat',
    '$_dog/meta.txt': 'a dog',
  };

  void use(CardFlipper flipper) {
    client = flipper;
    final live = ctrl = ProjectManagerController(
      client: flipper,
      display: VirtualDisplaySession.instance,
    );
    addTearDown(() async {
      live.dispose();
      await flipper.close();
    });
  }

  setUp(() {
    root = io.Directory.systemTemp.createTempSync('paint_import_unread');
    debugUseDocumentsRoot(root);
    addTearDown(() {
      debugUseDocumentsRoot(null);
      root.deleteSync(recursive: true);
    });
    recordKeptLines();
    use(CardFlipper(card()));
  });

  Future<Set<String>> imported() async {
    final local = await appDolphinAnimationsDirectory();
    return {
      for (final f in local.listSync(recursive: true).whereType<io.File>())
        f.path.substring(local.path.length + 1).replaceAll(r'\', '/'),
    };
  }

  test('nothing to say when every folder was read', () async {
    expect(await ctrl.importFromDevice(), 3);
    expect(await imported(), {
      'manifest.txt',
      'L1_Cat/meta.txt',
      'L1_Dog/meta.txt',
    });
    expect(ctrl.takeFailure(), isNull);

    expect(await ctrl.importFromDevice(), 0, reason: 'all of it is here now');
    expect(ctrl.takeFailure(), isNull);
    expect(keptAbout('[DolphinImporter]'), isEmpty);
  });

  test('no folder could be read', () async {
    client.files.remove(_manifest);
    client.silent.addAll([_cat, _dog]);

    expect(await ctrl.importFromDevice(), isNull);

    expect(ctrl.takeFailure(), startsWith('2 folders on the Flipper'));
    expect(await imported(), isEmpty);
  });

  test('one could not, and the rest is imported', () async {
    client.silent.add(_dog);

    expect(await ctrl.importFromDevice(), isNull);

    expect(ctrl.takeFailure(), startsWith('A folder on the Flipper'));
    expect(await imported(), {'manifest.txt', 'L1_Cat/meta.txt'});
  });

  test('one could not, and the rest matches already', () async {
    await ctrl.importFromDevice();
    client.silent.add(_dog);

    expect(await ctrl.importFromDevice(), isNull);

    expect(ctrl.takeFailure(), startsWith('A folder on the Flipper'));
  });

  group('the link drops', () {
    // Until it is back, every folder after it would count as one that could
    // not be read.
    test('and comes back: only the folder it dropped at is missing', () async {
      use(_DroppingFlipper(card(), back: true));

      expect(await ctrl.importFromDevice(), isNull);

      expect(ctrl.takeFailure(), startsWith('A folder on the Flipper'));
      expect(await imported(), {'manifest.txt', 'L1_Dog/meta.txt'});
    });

    test('and stays away: the import failed', () async {
      use(_DroppingFlipper(card()..remove(_manifest), back: false));

      expect(await ctrl.importFromDevice(), isNull);

      expect(ctrl.takeFailure(), l10n.paintImportFailed('${LinkDropped()}'));
    });
  });

  // The wait for a lost link would otherwise end with the second Flipper, and
  // the rest of the folders would be read from that one.
  test('the import stays with the Flipper it started on', () async {
    final flipper = _BindingFlipper(card());
    use(flipper);

    expect(await ctrl.importFromDevice(), 3);

    expect(flipper.asked, 7, reason: 'four listings and three files');
    expect(flipper.unbound, 0);
  });

  // Once for the import and not once a folder: a pack holds hundreds.
  test('the log says how many and why', () async {
    client.silent.addAll([_cat, _dog]);

    await ctrl.importFromDevice();

    final line = keptAbout('[DolphinImporter]').single;
    expect(line, contains('2 of 3'));
    expect(line, contains('no answer about'));
  });
}
