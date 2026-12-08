// The key dictionary page's controller: when it writes, what it writes, and
// what it refuses to write over.
//
// Run under testWidgets for its fake clock: saves wait a second after the last
// edit, and `tester.pump(duration)` is what moves that second along.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/key_dicts/key_dict_controller.dart';
import 'package:qunleashed/pages/tools/key_dicts/kinds.dart';

import 'key_dict_fakes.dart';

final _user = KeyDictKind.mfClassic.paths.user;
final _system = KeyDictKind.mfClassic.paths.system;

const _a = 'A0A1A2A3A4A5';
const _b = 'B0B1B2B3B4B5';
const _c = 'C0C1C2C3C4C5';

const _second = Duration(seconds: 1);

Future<KeyDictController> _loaded(
  FakeKeyDictDevice device, {
  FakeBuiltInCache? cache,
}) async {
  final controller = KeyDictController(
    kind: KeyDictKind.mfClassic,
    device: device,
    cache: cache ?? FakeBuiltInCache(),
  );
  await controller.reload();
  return controller;
}

List<String?> _keys(KeyDictController c) => [
  for (final line in c.document!.entries) line.key,
];

void main() {
  group('reading', () {
    testWidgets('no user file is an empty list, and a save creates it', (
      tester,
    ) async {
      final device = FakeKeyDictDevice();
      final controller = await _loaded(device);
      expect(controller.load, KeyDictLoad.ready);
      expect(controller.document!.entries, isEmpty);

      controller.add(_a, top: true);
      await tester.pump(_second);

      expect(device.text(_user), '$_a\n');
      expect(controller.save, KeyDictSave.saved);
      controller.dispose();
    });

    testWidgets('a file the Flipper has open is a read failure it can name', (
      tester,
    ) async {
      final device = FakeKeyDictDevice({_user: '$_a\n'});
      device.failNext['read $_user'] = alreadyOpen();
      final controller = await _loaded(device);

      expect(controller.load, KeyDictLoad.failed);
      expect(controller.loadFailure, KeyDictFailure.inUse);

      await controller.reload();
      expect(controller.load, KeyDictLoad.ready, reason: 'Retry works');
      expect(_keys(controller), [_a]);
      controller.dispose();
    });

    testWidgets('a failure after the Flipper went away says so', (
      tester,
    ) async {
      final device = FakeKeyDictDevice({_user: '$_a\n'})..alive = false;
      device.failNext['read $_user'] = StateError('session ended');
      final controller = await _loaded(device);

      expect(controller.loadFailure, KeyDictFailure.disconnected);
      controller.dispose();
    });
  });

  group('saving', () {
    testWidgets('a burst of edits is one write, a second after the last', (
      tester,
    ) async {
      final device = FakeKeyDictDevice({_user: '$_a\n'});
      final controller = await _loaded(device);

      controller.add(_b, top: false);
      expect(controller.save, KeyDictSave.pending);
      await tester.pump(const Duration(milliseconds: 600));
      controller.add(_c, top: false);
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        device.count('replace'),
        0,
        reason: 'the second edit restarted the wait',
      );

      await tester.pump(const Duration(milliseconds: 400));
      expect(device.count('replace'), 1);
      expect(device.text(_user), '$_a\n$_b\n$_c\n');
      expect(controller.save, KeyDictSave.saved);
      controller.dispose();
    });

    testWidgets('a file changed on the Flipper is reloaded, not written over', (
      tester,
    ) async {
      // The NFC app's "Save keys", or MFKey, added a key since the page read
      // the file. Writing the page's copy would delete it.
      final device = FakeKeyDictDevice({_user: '$_a\n'});
      final controller = await _loaded(device);

      controller.add(_b, top: false);
      device.writeBehind(_user, '$_a\n$_c\n');
      await tester.pump(_second);

      expect(device.count('replace'), 0);
      expect(device.text(_user), '$_a\n$_c\n', reason: 'untouched');
      expect(_keys(controller), [_a, _c], reason: 'what the Flipper holds');
      expect(controller.reloadedAfterChange, isTrue);
      expect(controller.save, KeyDictSave.saved);

      controller.add(_b, top: false);
      expect(controller.reloadedAfterChange, isFalse, reason: 'next edit');
      await tester.pump(_second);
      expect(device.text(_user), '$_a\n$_c\n$_b\n');
      controller.dispose();
    });

    testWidgets('a file deleted on the Flipper counts as changed', (
      tester,
    ) async {
      final device = FakeKeyDictDevice({_user: '$_a\n'});
      final controller = await _loaded(device);

      controller.add(_b, top: false);
      device.disk.remove(_user);
      await tester.pump(_second);

      expect(device.count('replace'), 0);
      expect(controller.document!.entries, isEmpty);
      expect(controller.reloadedAfterChange, isTrue);
      controller.dispose();
    });

    testWidgets('a refused write is kept on screen and retried', (
      tester,
    ) async {
      final device = FakeKeyDictDevice({_user: '$_a\n'});
      final controller = await _loaded(device);
      device.failNext['replace $_user'] = alreadyOpen();

      controller.add(_b, top: true);
      await tester.pump(_second);

      expect(controller.save, KeyDictSave.failed);
      expect(controller.saveFailure, KeyDictFailure.inUse);
      expect(_keys(controller), [_b, _a], reason: 'the edit is not dropped');
      expect(device.text(_user), '$_a\n');

      await controller.retry();
      expect(controller.save, KeyDictSave.saved);
      expect(controller.saveFailure, isNull);
      expect(device.text(_user), '$_b\n$_a\n');
      controller.dispose();
    });

    testWidgets('an edit made while a write is out goes in the next one', (
      tester,
    ) async {
      final device = FakeKeyDictDevice({_user: '$_a\n'});
      final controller = await _loaded(device);
      final hold = device.holdReplace = Completer<void>();

      controller.add(_b, top: false);
      await tester.pump(_second);
      expect(device.count('replace'), 1);
      expect(controller.save, KeyDictSave.saving);

      controller.add(_c, top: false);
      expect(
        controller.save,
        KeyDictSave.saving,
        reason: 'still saving, not back to pending',
      );
      await tester.pump(_second);
      expect(device.count('replace'), 1, reason: 'waits for the first');

      device.holdReplace = null;
      hold.complete();
      await tester.pump();

      expect(device.count('replace'), 2);
      expect(device.text(_user), '$_a\n$_b\n$_c\n');
      expect(controller.save, KeyDictSave.saved);
      controller.dispose();
    });

    testWidgets('a move and its undo write nothing', (tester) async {
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n'});
      final controller = await _loaded(device);

      controller.move(0, 1);
      controller.move(1, 0);
      await tester.pump(_second);

      expect(device.count('replace'), 0);
      expect(device.count('md5'), 0, reason: 'not even a check');
      expect(controller.save, KeyDictSave.saved);
      controller.dispose();
    });

    testWidgets('leaving with an edit waiting still saves it', (tester) async {
      final device = FakeKeyDictDevice({_user: '$_a\n'});
      final controller = await _loaded(device);

      controller.remove(0);
      controller.dispose();
      await tester.pump();

      expect(device.text(_user), '');
      await tester.pump(_second);
      expect(device.count('replace'), 1, reason: 'not twice');
    });

    testWidgets('a reload is refused while an edit is waiting', (tester) async {
      final device = FakeKeyDictDevice({_user: '$_a\n'});
      final controller = await _loaded(device);

      controller.add(_b, top: false);
      await controller.reload();
      expect(device.count('read'), 1, reason: 'only the first');
      expect(_keys(controller), [_a, _b]);

      await tester.pump(_second);
      expect(device.text(_user), '$_a\n$_b\n');
      controller.dispose();
    });

    testWidgets('a reload is refused while a refused edit is unsaved', (
      tester,
    ) async {
      final device = FakeKeyDictDevice({_user: '$_a\n'});
      final controller = await _loaded(device);
      device.failNext['replace $_user'] = alreadyOpen();

      controller.add(_b, top: false);
      await tester.pump(_second);
      expect(controller.save, KeyDictSave.failed);

      await controller.reload();
      expect(device.count('read'), 1, reason: 'only the first');
      expect(_keys(controller), [_a, _b], reason: 'the edit is still here');
      controller.dispose();
    });

    testWidgets('remove and restore put a line back where it was', (
      tester,
    ) async {
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n$_c\n'});
      final controller = await _loaded(device);

      final line = controller.remove(1)!;
      expect(_keys(controller), [_a, _c]);
      controller.restore(line, 1);
      expect(_keys(controller), [_a, _b, _c]);

      await tester.pump(_second);
      expect(device.count('replace'), 0, reason: 'nothing changed in the end');
      controller.dispose();
    });
  });

  group('the built-in list', () {
    testWidgets('is read once per firmware: then from the copy kept', (
      tester,
    ) async {
      final device = FakeKeyDictDevice({_system: '# stock\n$_c\n$_a\n'});
      final cache = FakeBuiltInCache();

      final first = await _loaded(device, cache: cache);
      expect(first.isBuiltIn(_a), isFalse, reason: 'not read yet');
      await first.loadBuiltIn();
      expect(first.builtIn, [_c, _a], reason: 'file order, comments dropped');
      expect(first.isBuiltIn(_a), isTrue);
      expect(device.count('readLarge'), 1);
      expect(cache.puts, 1);
      first.dispose();

      final second = await _loaded(device, cache: cache);
      await second.loadBuiltIn();
      expect(second.builtIn, [_c, _a]);
      expect(device.count('readLarge'), 1, reason: 'came from the copy');
      second.dispose();
    });

    testWidgets('a firmware update is read afresh', (tester) async {
      final device = FakeKeyDictDevice({_system: '$_a\n'});
      final cache = FakeBuiltInCache();
      final first = await _loaded(device, cache: cache);
      await first.loadBuiltIn();
      first.dispose();

      device.writeBehind(_system, '$_a\n$_b\n');
      final second = await _loaded(device, cache: cache);
      await second.loadBuiltIn();
      expect(second.builtIn, [_a, _b]);
      expect(device.count('readLarge'), 2);
      second.dispose();
    });

    testWidgets('no built-in file is said, not an error', (tester) async {
      final device = FakeKeyDictDevice({_user: '$_a\n'});
      final controller = await _loaded(device);
      await controller.loadBuiltIn();

      expect(controller.builtInMissing, isTrue);
      expect(controller.builtIn, isEmpty);
      expect(controller.builtInFailure, isNull);
      expect(device.count('readLarge'), 0);
      controller.dispose();
    });

    testWidgets('a failed read can be retried', (tester) async {
      final device = FakeKeyDictDevice({_system: '$_a\n'});
      device.failNext['readLarge $_system'] = alreadyOpen();
      final controller = await _loaded(device);

      await controller.loadBuiltIn();
      expect(controller.builtInFailure, KeyDictFailure.inUse);
      expect(controller.builtIn, isNull);

      await controller.loadBuiltIn();
      expect(controller.builtInFailure, isNull);
      expect(controller.builtIn, [_a]);
      controller.dispose();
    });
  });
}
