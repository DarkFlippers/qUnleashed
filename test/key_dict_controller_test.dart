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
final _backup = KeyDictKind.mfClassic.paths.backup;
final _tmp = '${KeyDictKind.mfClassic.paths.user}.tmp';

const _a = 'A0A1A2A3A4A5';
const _b = 'B0B1B2B3B4B5';
const _c = 'C0C1C2C3C4C5';
const _d = 'D0D1D2D3D4D5';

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
      device.failNext['read $_user'] = noAnswer();
      final controller = await _loaded(device);

      expect(controller.load, KeyDictLoad.failed);
      expect(controller.loadFailure, KeyDictFailure.busy);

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

    testWidgets('nothing is edited while the list on screen is not the one '
        'read', (tester) async {
      // A read that failed after an earlier one worked leaves that earlier
      // list on screen; an edit to it would be written over whatever the
      // Flipper holds now.
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n'});
      final controller = await _loaded(device);
      device.failNext['read $_user'] = noAnswer();
      await controller.reload();
      expect(controller.load, KeyDictLoad.failed);
      expect(controller.document, isNotNull);

      controller.add(_c, top: true);
      expect(controller.remove([controller.document!.entries[0]]), isNull);
      controller.move(0, 1);
      controller.replace(0, _c);
      await tester.pump(_second);

      expect(_keys(controller), [_a, _b]);
      expect(controller.save, KeyDictSave.saved);
      expect(device.count('replace'), 0);
      controller.dispose();
    });
  });

  group("the page's own copy", () {
    testWidgets('a .tmp the file is the start of is taken as the list', (
      tester,
    ) async {
      // The page was gone before the failed rename could be retried: the
      // .tmp is the only whole copy, and the file ends in half a line.
      final device = FakeKeyDictDevice({
        _user: '# mine\n$_c\nB0B1',
        _tmp: '# mine\n$_c\n$_b\n$_a\n',
      });
      final controller = await _loaded(device);

      expect(_keys(controller), [_c, _b, _a]);
      await tester.pump(_second);
      expect(device.text(_user), '# mine\n$_c\n$_b\n$_a\n');
      expect(device.disk.containsKey(_tmp), isFalse, reason: 'renamed');
      expect(controller.save, KeyDictSave.saved);
      controller.dispose();
    });

    testWidgets('one taken in and then undone is still written over', (
      tester,
    ) async {
      // Left there, the copy would put B and C back on the next visit.
      final device = FakeKeyDictDevice({
        _user: '$_a\n',
        _tmp: '$_a\n$_b\n$_c\n',
      });
      final controller = await _loaded(device);
      controller.remove([controller.document!.entries[2]]);
      controller.remove([controller.document!.entries[1]]);
      await tester.pump(_second);

      expect(controller.save, KeyDictSave.saved);
      expect(device.disk.containsKey(_tmp), isFalse);
      expect(device.text(_user), '$_a\n');
      controller.dispose();
    });

    testWidgets('so is one beside no file at all', (tester) async {
      // The rename removed the file, and its copy never opened the new one.
      final device = FakeKeyDictDevice({_tmp: '$_a\n$_b\n'});
      final controller = await _loaded(device);

      expect(_keys(controller), [_a, _b]);
      await tester.pump(_second);
      expect(device.text(_user), '$_a\n$_b\n');
      controller.dispose();
    });

    testWidgets('one beside a whole file it is not the start of is left '
        'alone', (tester) async {
      // A save that never reached its rename, deleting B: the user was told
      // it did not land, and B is still on the card.
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n', _tmp: '$_a\n'});
      final controller = await _loaded(device);

      expect(_keys(controller), [_a, _b]);
      expect(controller.save, KeyDictSave.saved);
      await tester.pump(_second);
      expect(device.count('replace'), 0);
      controller.dispose();
    });

    testWidgets('and one the same as the file', (tester) async {
      // A rename that finished and did not get as far as removing its source.
      final device = FakeKeyDictDevice({_user: '$_a\n', _tmp: '$_a\n'});
      final controller = await _loaded(device);

      expect(controller.save, KeyDictSave.saved);
      controller.dispose();
    });

    testWidgets('and one whose upload was cut short', (tester) async {
      final device = FakeKeyDictDevice({
        _user: '$_a\n',
        _tmp: '$_a\n$_b\nC0C1',
      });
      final controller = await _loaded(device);

      expect(_keys(controller), [_a]);
      expect(controller.save, KeyDictSave.saved);
      controller.dispose();
    });

    testWidgets('a cut that gained a newline since still counts', (
      tester,
    ) async {
      final device = FakeKeyDictDevice({
        _user: '$_c\nB0B1\n',
        _tmp: '$_c\n$_b\n$_a\n',
      });
      final controller = await _loaded(device);

      expect(_keys(controller), [_c, _b, _a]);
      controller.dispose();
    });

    testWidgets('and one longer than a file that changed since', (
      tester,
    ) async {
      // The save that never reached its rename added C; then A was deleted
      // on the Flipper. Shorter, and not its start.
      final device = FakeKeyDictDevice({
        _user: '$_b\n',
        _tmp: '$_c\n$_a\n$_b\n',
      });
      final controller = await _loaded(device);

      expect(_keys(controller), [_b]);
      expect(controller.save, KeyDictSave.saved);
      controller.dispose();
    });

    testWidgets('names on the card are matched without case', (tester) async {
      // FAT: a dictionary written in capitals is the same file.
      final device = FakeKeyDictDevice({_user: '$_a\n'})
        ..listedAs[_user] = _user.toUpperCase();
      final controller = await _loaded(device);

      expect(_keys(controller), [_a]);
      controller.dispose();
    });
  });

  group("the recovery tools' copy", () {
    testWidgets('keys only in the copy are put back on top, saved, and the '
        'copy deleted', (tester) async {
      // Recovery wrote the copy, then failed part-way through the dictionary:
      // its next run would take the union of the two. So does this page.
      final device = FakeKeyDictDevice({
        _user: '$_a\n',
        _backup: '$_b\n$_a\n$_c\n',
      });
      final controller = await _loaded(device);

      expect(_keys(controller), [_b, _c, _a]);
      expect(controller.save, KeyDictSave.pending);

      await tester.pump(_second);
      expect(device.text(_user), '$_b\n$_c\n$_a\n');
      expect(device.disk.containsKey(_backup), isFalse);
      expect(controller.save, KeyDictSave.saved);
      controller.dispose();
    });

    testWidgets('a copy that adds nothing is deleted with the next save', (
      tester,
    ) async {
      // Left alone, it would bring back at the next recovery run a key
      // deleted here.
      final device = FakeKeyDictDevice({
        _user: '$_a\n$_b\n',
        _backup: '$_a\n$_b\n',
      });
      final controller = await _loaded(device);
      expect(controller.save, KeyDictSave.saved, reason: 'nothing to put back');

      controller.remove([controller.document!.entries[1]]);
      await tester.pump(_second);

      expect(device.text(_user), '$_a\n');
      expect(device.disk.containsKey(_backup), isFalse);
      controller.dispose();
    });

    testWidgets('a copy that cannot be deleted is tried again next save', (
      tester,
    ) async {
      final device = FakeKeyDictDevice({_user: '$_a\n', _backup: '$_a\n'});
      device.failNext['delete $_backup'] = alreadyOpen();
      final controller = await _loaded(device);

      controller.add(_b, top: false);
      await tester.pump(_second);
      expect(controller.save, KeyDictSave.saved, reason: 'the save landed');
      expect(device.disk.containsKey(_backup), isTrue);

      controller.add(_c, top: false);
      await tester.pump(_second);
      expect(device.countOf('delete', _backup), 2);
      expect(device.disk.containsKey(_backup), isFalse);
      controller.dispose();
    });
  });

  group('a write of unknown outcome', () {
    testWidgets('then a file changed on the Flipper is reloaded: a key '
        'deleted here stays deleted', (tester) async {
      // The delete of B landed with its answer lost, and MFKey added C
      // after it. Merging the file back in would put B back too.
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n'});
      final controller = await _loaded(device);
      device.failAfter['replace $_user'] = noAnswer();

      controller.remove([controller.document!.entries[1]]);
      await tester.pump(_second);
      expect(controller.save, KeyDictSave.failed);

      device.writeBehind(_user, '$_a\n$_c\n');
      await controller.retry();

      expect(_keys(controller), [_a, _c]);
      expect(controller.reloadedAfterChange, isTrue);
      expect(device.text(_user), '$_a\n$_c\n');
      controller.dispose();
    });

    testWidgets('one that never landed, then a change, is reloaded too', (
      tester,
    ) async {
      final device = FakeKeyDictDevice({_user: '$_a\n'});
      final controller = await _loaded(device);
      device.failNext['replace $_user'] = noAnswer();

      controller.add(_b, top: false);
      await tester.pump(_second);
      device.writeBehind(_user, '$_a\n$_c\n');
      await controller.retry();

      expect(_keys(controller), [_a, _c]);
      expect(controller.reloadedAfterChange, isTrue);
      controller.dispose();
    });

    testWidgets('then a file cut short by its own rename: nothing is lost', (
      tester,
    ) async {
      // The firmware's rename removes the file, then copies the new one onto
      // it; a copy that fails part-way leaves half a list.
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n'});
      final controller = await _loaded(device);
      device.failInRename[_user] = StateError('copy failed');

      controller.add(_c, top: false);
      await tester.pump(_second);
      expect(controller.save, KeyDictSave.failed);
      device.writeBehind(_user, '$_a\nB0B1');

      await controller.retry();

      expect(device.text(_user), '$_a\n$_b\n$_c\n');
      expect(controller.save, KeyDictSave.saved);
      expect(controller.reloadedAfterChange, isFalse);
      controller.dispose();
    });

    testWidgets('and one that gained a newline since', (tester) async {
      // Every dictionary app on the Flipper ends a file in a newline when it
      // opens one that lacks it.
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n'});
      final controller = await _loaded(device);
      device.failInRename[_user] = StateError('copy failed');

      controller.add(_c, top: false);
      await tester.pump(_second);
      device.writeBehind(_user, '$_a\nB0B1\n');

      await controller.retry();

      expect(device.text(_user), '$_a\n$_b\n$_c\n');
      expect(controller.reloadedAfterChange, isFalse);
      controller.dispose();
    });

    testWidgets('then no file at all: its rename removed it', (tester) async {
      final device = FakeKeyDictDevice({_user: '$_a\n'});
      final controller = await _loaded(device);
      device.failInRename[_user] = StateError('copy failed');

      controller.add(_b, top: false);
      await tester.pump(_second);
      device.disk.remove(_user);

      await controller.retry();

      expect(device.text(_user), '$_a\n$_b\n');
      expect(controller.save, KeyDictSave.saved);
      controller.dispose();
    });

    testWidgets('an empty list whose rename left no file is saved', (
      tester,
    ) async {
      final device = FakeKeyDictDevice({_user: '$_a\n'});
      final controller = await _loaded(device);
      device.failInRename[_user] = StateError('copy failed');

      controller.remove([controller.document!.entries[0]]);
      await tester.pump(_second);
      device.disk.remove(_user);

      await controller.retry();

      expect(controller.save, KeyDictSave.saved);
      expect(controller.reloadedAfterChange, isFalse);
      controller.dispose();
    });

    testWidgets('one that never reached its rename, then the last key deleted '
        'on the Flipper, is reloaded', (tester) async {
      // The file is the start of what was written, and the copy is still
      // beside it, but nothing of this page's touched the file: the MD5
      // check went unanswered, and B was deleted there.
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n'});
      final controller = await _loaded(device);
      device.failAtCheck[_user] = noAnswer();

      controller.add(_c, top: false);
      await tester.pump(_second);
      device.writeBehind(_user, '$_a\n');
      await controller.retry();

      expect(_keys(controller), [_a]);
      expect(controller.reloadedAfterChange, isTrue);
      expect(device.text(_user), '$_a\n');
      controller.dispose();
    });

    testWidgets('one that landed, then its last key deleted on the Flipper, '
        'is reloaded', (tester) async {
      // The rename finished, so the copy beside the file is gone.
      final device = FakeKeyDictDevice({_user: '$_a\n'});
      final controller = await _loaded(device);
      device.failAfter['replace $_user'] = noAnswer();

      controller.add(_b, top: false);
      controller.add(_c, top: false);
      await tester.pump(_second);
      device.writeBehind(_user, '$_a\n$_b\n');
      await controller.retry();

      expect(_keys(controller), [_a, _b]);
      expect(controller.reloadedAfterChange, isTrue);
      expect(controller.save, KeyDictSave.saved, reason: 'no copy to consume');
      controller.dispose();
    });

    testWidgets('a rename an app got in ahead of is busy, and a change after '
        'it is reloaded', (tester) async {
      // It wrote nothing; the app that opened the file then deleted B.
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n'});
      final controller = await _loaded(device);
      device.failInRename[_user] = stillThere();

      controller.add(_c, top: false);
      await tester.pump(_second);
      expect(controller.saveFailure, KeyDictFailure.busy);
      device.writeBehind(_user, '$_a\n');
      await controller.retry();

      expect(_keys(controller), [_a]);
      expect(controller.reloadedAfterChange, isTrue);
      controller.dispose();
    });

    testWidgets('even when the copy beside it could not be deleted', (
      tester,
    ) async {
      // The file is the start of that copy, but the refusal says nothing of
      // this page's touched it.
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n'});
      final controller = await _loaded(device);
      device.failInRename[_user] = stillThere();

      controller.add(_c, top: false);
      await tester.pump(_second);
      device.writeBehind(_tmp, '$_a\n$_b\n$_c\n');
      device.writeBehind(_user, '$_a\n');
      await controller.retry();

      expect(_keys(controller), [_a]);
      expect(controller.reloadedAfterChange, isTrue);
      controller.dispose();
    });

    testWidgets('a cut that gains a newline before it is written again is '
        'still written over', (tester) async {
      // Cut short, then the write over it stopped at its MD5 check - and a
      // dictionary app on the Flipper opened the file meanwhile.
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n'});
      final controller = await _loaded(device);
      device.failInRename[_user] = StateError('copy failed');

      controller.add(_c, top: false);
      await tester.pump(_second);
      device.writeBehind(_user, '$_a\nB0B1');
      device.failAtCheck[_user] = noAnswer();
      await controller.retry();
      expect(controller.save, KeyDictSave.failed);

      device.writeBehind(_user, '$_a\nB0B1\n');
      await controller.retry();

      expect(device.text(_user), '$_a\n$_b\n$_c\n');
      expect(controller.reloadedAfterChange, isFalse);
      controller.dispose();
    });

    testWidgets('a reload after a refused save does not take its copy back', (
      tester,
    ) async {
      // B was deleted on the Flipper, and the copy of the refused save could
      // not be deleted: the file is the start of it.
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n'})
        ..discardFails = true;
      final controller = await _loaded(device);

      controller.add(_c, top: false);
      device.writeBehind(_user, '$_a\n');
      await tester.pump(_second);

      expect(_keys(controller), [_a]);
      expect(controller.reloadedAfterChange, isTrue);
      expect(controller.save, KeyDictSave.pending, reason: 'its copy is next');
      device.discardFails = false;
      await tester.pump(_second);
      expect(device.disk.containsKey(_tmp), isFalse, reason: 'written over');
      expect(device.text(_user), '$_a\n');
      controller.dispose();
    });

    testWidgets('a reload after a write in doubt leaves its copy alone', (
      tester,
    ) async {
      // The rename failed, and then an app added D: a change, reloaded. Had
      // the rename cut the file short first, its copy would be the only
      // whole one of the keys past the cut.
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n'});
      final controller = await _loaded(device);
      device.failInRename[_user] = StateError('copy failed');

      controller.add(_c, top: false);
      await tester.pump(_second);
      expect(device.disk.containsKey(_tmp), isTrue);
      device.writeBehind(_user, '$_a\n$_b\n$_d\n');
      await controller.retry();

      expect(_keys(controller), [_a, _b, _d]);
      expect(controller.reloadedAfterChange, isTrue);
      expect(controller.save, KeyDictSave.saved);
      await tester.pump(_second);
      expect(device.disk.containsKey(_tmp), isTrue);
      expect(device.count('replace'), 1);
      controller.dispose();
    });

    testWidgets('a refused save followed by a failed read is reloaded on '
        'Retry, not merged', (tester) async {
      // Refused by the MD5 check, the write certainly did not land.
      final device = FakeKeyDictDevice({_user: '$_a\n'});
      final controller = await _loaded(device);

      controller.add(_b, top: false);
      device.writeBehind(_user, '$_a\n$_c\n');
      device.failNext['read $_user'] = noAnswer();
      await tester.pump(_second);

      expect(controller.save, KeyDictSave.failed);
      expect(controller.saveFailure, KeyDictFailure.busy);
      expect(_keys(controller), [_a, _b], reason: 'nothing read to replace it');
      expect(device.text(_user), '$_a\n$_c\n');

      await controller.retry();
      expect(_keys(controller), [_a, _c]);
      expect(controller.reloadedAfterChange, isTrue);
      expect(device.text(_user), '$_a\n$_c\n');
      controller.dispose();
    });

    testWidgets('a last key deleted on the Flipper after a write in doubt '
        'landed is not written back', (tester) async {
      // The NFC app deletes in place: an empty file, as a new one would be.
      final device = FakeKeyDictDevice({});
      final controller = await _loaded(device);
      device.failAfter['replace $_user'] = noAnswer();

      controller.add(_a, top: false);
      await tester.pump(_second);
      device.writeBehind(_user, '');
      await controller.retry();

      expect(_keys(controller), isEmpty);
      expect(controller.reloadedAfterChange, isTrue);
      expect(device.text(_user), '');
      controller.dispose();
    });

    testWidgets('nor is a file put back as it was read after a write in doubt '
        'landed', (tester) async {
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n'});
      final controller = await _loaded(device);
      device.failAfter['replace $_user'] = noAnswer();

      controller.remove([controller.document!.entries[1]]);
      await tester.pump(_second);
      device.writeBehind(_user, '$_a\n$_b\n');
      await controller.retry();

      expect(_keys(controller), [_a, _b]);
      expect(controller.reloadedAfterChange, isTrue);
      expect(device.text(_user), '$_a\n$_b\n');
      controller.dispose();
    });

    testWidgets('a write in doubt of the bytes already there is made again', (
      tester,
    ) async {
      // The file matching it proves nothing: its copy may still stand.
      final device = FakeKeyDictDevice({_user: '$_a\n', _tmp: '$_a\n$_b\n'});
      final controller = await _loaded(device);
      controller.remove([controller.document!.entries[1]]);
      device.failInRename[_user] = StateError('no answer');
      await tester.pump(_second);
      expect(controller.save, KeyDictSave.failed);

      await controller.retry();
      expect(controller.save, KeyDictSave.saved);
      expect(device.disk.containsKey(_tmp), isFalse);
      expect(device.count('replace'), 2);
      controller.dispose();
    });

    testWidgets('after a refused save whose read failed, an edit back to the '
        'last list read reads the file again', (tester) async {
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n'});
      final controller = await _loaded(device);

      controller.add(_c, top: false);
      device.writeBehind(_user, '$_a\n');
      device.failNext['read $_user'] = noAnswer();
      await tester.pump(_second);
      expect(controller.save, KeyDictSave.failed);

      controller.remove([controller.document!.entries[2]]);
      await tester.pump(_second);

      expect(_keys(controller), [_a], reason: 'read again, not called saved');
      expect(controller.reloadedAfterChange, isTrue);
      expect(controller.save, KeyDictSave.saved);
      expect(device.count('replace'), 1);
      controller.dispose();
    });

    testWidgets('so does Retry after an undo of a write in doubt the '
        'Flipper then changed', (tester) async {
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n'});
      final controller = await _loaded(device);
      device.failAfter['replace $_user'] = noAnswer();

      final removed = controller.remove([controller.document!.entries[1]])!;
      await tester.pump(_second);
      device.writeBehind(_user, '$_a\n$_c\n');
      device.failNext['read $_user'] = noAnswer();
      controller.restore(removed);
      await tester.pump(_second);
      expect(controller.save, KeyDictSave.failed);

      await controller.retry();
      expect(_keys(controller), [_a, _c]);
      expect(controller.reloadedAfterChange, isTrue);
      expect(controller.save, KeyDictSave.saved);
      expect(device.text(_user), '$_a\n$_c\n');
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

      expect(device.disk.containsKey(_user), isFalse, reason: 'not recreated');
      expect(controller.document!.entries, isEmpty);
      expect(controller.reloadedAfterChange, isTrue);
      controller.dispose();
    });

    testWidgets('a file created on the Flipper after it was read as missing '
        'counts as changed', (tester) async {
      // MFKey saved the first key it found while the page showed an empty
      // list: "no file" is a state of the card like any other.
      final device = FakeKeyDictDevice();
      final controller = await _loaded(device);

      controller.add(_b, top: false);
      device.writeBehind(_user, '$_c\n');
      await tester.pump(_second);

      expect(device.text(_user), '$_c\n');
      expect(_keys(controller), [_c]);
      expect(controller.reloadedAfterChange, isTrue);
      controller.dispose();
    });

    testWidgets('a refused write is kept on screen and retried', (
      tester,
    ) async {
      final device = FakeKeyDictDevice({_user: '$_a\n'});
      final controller = await _loaded(device);
      device.failNext['replace $_user'] = noAnswer();

      controller.add(_b, top: true);
      await tester.pump(_second);

      expect(controller.save, KeyDictSave.failed);
      expect(controller.saveFailure, KeyDictFailure.busy);
      expect(_keys(controller), [_b, _a], reason: 'the edit is not dropped');
      expect(device.text(_user), '$_a\n');

      await controller.retry();
      expect(controller.save, KeyDictSave.saved);
      expect(controller.saveFailure, isNull);
      expect(device.text(_user), '$_b\n$_a\n');
      controller.dispose();
    });

    testWidgets('a rename an app got in ahead of is busy too', (tester) async {
      final device = FakeKeyDictDevice({_user: '$_a\n'});
      final controller = await _loaded(device);
      device.failNext['replace $_user'] = stillThere();

      controller.add(_b, top: true);
      await tester.pump(_second);

      expect(controller.save, KeyDictSave.failed);
      expect(controller.saveFailure, KeyDictFailure.busy);
      controller.dispose();
    });

    testWidgets('a copy a failed write left is consumed before the page says '
        'saved', (tester) async {
      // Added B, which did not land; then took it out again. Left there, the
      // copy would put B back on the next visit.
      final device = FakeKeyDictDevice({_user: '$_a\n'});
      final controller = await _loaded(device);
      device.failAtCheck[_user] = noAnswer();

      controller.add(_b, top: false);
      await tester.pump(_second);
      expect(device.disk.containsKey(_tmp), isTrue);

      controller.remove([controller.document!.entries[1]]);
      await tester.pump(_second);

      expect(controller.save, KeyDictSave.saved);
      expect(device.disk.containsKey(_tmp), isFalse);
      expect(device.text(_user), '$_a\n');
      controller.dispose();
    });

    testWidgets('an empty file a dictionary app made is no change', (
      tester,
    ) async {
      // Opening a dictionary creates it when it is not there.
      final device = FakeKeyDictDevice({});
      final controller = await _loaded(device);

      controller.add(_a, top: false);
      device.writeBehind(_user, '');
      await tester.pump(_second);

      expect(controller.reloadedAfterChange, isFalse);
      expect(device.text(_user), '$_a\n');
      controller.dispose();
    });

    testWidgets('a newline a dictionary app put on the file is no change', (
      tester,
    ) async {
      final device = FakeKeyDictDevice({_user: _a});
      final controller = await _loaded(device);

      controller.add(_b, top: false);
      device.writeBehind(_user, '$_a\n');
      await tester.pump(_second);

      expect(controller.reloadedAfterChange, isFalse);
      expect(device.text(_user), '$_a\n$_b\n');
      controller.dispose();
    });

    testWidgets('a write found landed after its answer was lost writes '
        'nothing more', (tester) async {
      final device = FakeKeyDictDevice({_user: '$_a\n'});
      final controller = await _loaded(device);
      device.failAfter['replace $_user'] = noAnswer();

      controller.add(_b, top: false);
      await tester.pump(_second);
      await controller.retry();

      expect(controller.save, KeyDictSave.saved);
      expect(device.count('replace'), 1);
      controller.dispose();
    });

    testWidgets('a write that landed with its answer lost is not taken for '
        'a change made on the Flipper', (tester) async {
      final device = FakeKeyDictDevice({_user: '$_a\n'});
      final controller = await _loaded(device);
      device.failAfter['replace $_user'] = TimeoutException('no answer');

      controller.add(_b, top: false);
      await tester.pump(_second);
      expect(controller.save, KeyDictSave.failed);
      expect(device.text(_user), '$_a\n$_b\n', reason: 'it did land');

      controller.add(_c, top: false);
      await tester.pump(_second);

      expect(controller.reloadedAfterChange, isFalse);
      expect(controller.save, KeyDictSave.saved);
      expect(device.text(_user), '$_a\n$_b\n$_c\n');
      controller.dispose();
    });

    testWidgets('a delete undone after its answer was lost is written back', (
      tester,
    ) async {
      // The list on screen is the one last read, but the Flipper holds the
      // delete: saved only once the key is back on the card.
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n'});
      final controller = await _loaded(device);
      device.failAfter['replace $_user'] = TimeoutException('no answer');

      final removed = controller.remove([controller.document!.entries[1]])!;
      await tester.pump(_second);
      expect(device.text(_user), '$_a\n');

      controller.restore(removed);
      await tester.pump(_second);

      expect(device.text(_user), '$_a\n$_b\n');
      expect(controller.save, KeyDictSave.saved);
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

      controller.remove([controller.document!.entries[0]]);
      controller.dispose();
      await tester.pump();

      expect(device.text(_user), '');
    });

    testWidgets('leaving while a write is out saves the edit made during it', (
      tester,
    ) async {
      final device = FakeKeyDictDevice({_user: '$_a\n'});
      final controller = await _loaded(device);
      final hold = device.holdReplace = Completer<void>();

      controller.add(_b, top: false);
      await tester.pump(_second);
      controller.add(_c, top: false);
      controller.dispose();

      device.holdReplace = null;
      hold.complete();
      await tester.pump();

      expect(device.text(_user), '$_a\n$_b\n$_c\n');
    });

    testWidgets('a reload is refused while an edit is waiting', (tester) async {
      final device = FakeKeyDictDevice({_user: '$_a\n'});
      final controller = await _loaded(device);

      controller.add(_b, top: false);
      await controller.reload();
      expect(device.countOf('read', _user), 1, reason: 'only the first');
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
      device.failNext['replace $_user'] = noAnswer();

      controller.add(_b, top: false);
      await tester.pump(_second);
      expect(controller.save, KeyDictSave.failed);

      await controller.reload();
      expect(device.countOf('read', _user), 1, reason: 'only the first');
      expect(_keys(controller), [_a, _b], reason: 'the edit is still here');
      controller.dispose();
    });
  });

  group('settle', () {
    testWidgets('saves a waiting edit now, without the second', (tester) async {
      final device = FakeKeyDictDevice({_user: '$_a\n'});
      final controller = await _loaded(device);

      controller.add(_b, top: false);
      await controller.settle();

      expect(device.text(_user), '$_a\n$_b\n');
      expect(controller.save, KeyDictSave.saved);
      controller.dispose();
    });

    testWidgets('waits for a write that is out, then the edit behind it', (
      tester,
    ) async {
      final device = FakeKeyDictDevice({_user: '$_a\n'});
      final controller = await _loaded(device);
      final hold = device.holdReplace = Completer<void>();

      controller.add(_b, top: false);
      await tester.pump(_second);
      controller.add(_c, top: false);

      var settled = false;
      unawaited(controller.settle().then((_) => settled = true));
      await tester.pump();
      expect(settled, isFalse, reason: 'the first write is still out');

      device.holdReplace = null;
      hold.complete();
      await tester.pump();

      expect(settled, isTrue);
      expect(device.text(_user), '$_a\n$_b\n$_c\n');
      expect(controller.save, KeyDictSave.saved);
      controller.dispose();
    });

    testWidgets('returns on a failed save, leaving it failed', (tester) async {
      final device = FakeKeyDictDevice({_user: '$_a\n'});
      final controller = await _loaded(device);
      device.failNext['replace $_user'] = noAnswer();

      controller.add(_b, top: false);
      await controller.settle();

      expect(controller.save, KeyDictSave.failed);
      expect(device.count('replace'), 1, reason: 'not retried by itself');
      controller.dispose();
    });
  });

  group('delete', () {
    testWidgets('takes the line handed to it, wherever it is by then', (
      tester,
    ) async {
      // Two rows swiped away in one frame: the second is handed over after
      // the first is gone, by when it has moved up into the first's place.
      // The comment is a line of the file, and no place in the list.
      final device = FakeKeyDictDevice({_user: '# mine\n$_a\n$_b\n$_c\n$_d\n'});
      final controller = await _loaded(device);
      final [_, b, c, _] = controller.document!.entries;

      controller.remove([b]);
      final removed = controller.remove([c])!;

      expect(_keys(controller), [_a, _d]);
      expect(removed.lines.single.at, 1, reason: 'where Undo puts it back');
      await tester.pump(_second);
      expect(device.text(_user), '# mine\n$_a\n$_d\n');
      controller.dispose();
    });

    testWidgets('of one copy of a key takes that copy, not the first', (
      tester,
    ) async {
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n$_a\n$_c\n$_a\n'});
      final controller = await _loaded(device);

      controller.remove([controller.document!.entries[2]]);

      expect(_keys(controller), [_a, _b, _c, _a]);
      controller.dispose();
    });

    testWidgets('of a line the list no longer holds does nothing', (
      tester,
    ) async {
      // Read again under the row: its key is another line object now, and
      // another key has its place.
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n'});
      final controller = await _loaded(device);
      final stale = controller.document!.entries[1];
      device.writeBehind(_user, '$_b\n$_a\n');
      await controller.reload();

      expect(controller.remove([stale]), isNull);
      expect(_keys(controller), [_b, _a]);
      await tester.pump(_second);
      expect(device.count('replace'), 0);
      controller.dispose();
    });
  });

  group('moving several', () {
    testWidgets('to the bottom keeps their order, as one edit', (tester) async {
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n$_c\n$_d\n'});
      final controller = await _loaded(device);
      final [a, b, _, _] = controller.document!.entries;
      var edits = 0;
      controller.addListener(() => edits++);

      controller.moveToEnd([a, b], top: false);

      expect(_keys(controller), [_c, _d, _a, _b]);
      expect(edits, 1);
      controller.dispose();
    });
  });

  group('undo', () {
    testWidgets('of several puts each back where it was, as one edit', (
      tester,
    ) async {
      // Two side by side: put back bottom first, the lower would land below
      // the key that was under both.
      final device = FakeKeyDictDevice({_user: '# mine\n$_a\n$_b\n$_c\n$_d\n'});
      final controller = await _loaded(device);
      final [_, b, c, _] = controller.document!.entries;

      var edits = 0;
      controller.addListener(() => edits++);
      final removed = controller.remove([c, b])!;
      expect(edits, 1, reason: 'one edit for the two');
      expect(_keys(controller), [_a, _d]);
      expect(
        [for (final r in removed.lines) r.at],
        [1, 2],
        reason: 'top first',
      );
      await tester.pump(_second);
      expect(device.text(_user), '# mine\n$_a\n$_d\n');
      expect(device.count('replace'), 1, reason: 'one write for the two');

      edits = 0;
      controller.restore(removed);
      expect(edits, 1, reason: 'one edit for the two');
      expect(_keys(controller), [_a, _b, _c, _d]);
      await tester.pump(_second);
      expect(device.text(_user), '# mine\n$_a\n$_b\n$_c\n$_d\n');
      controller.dispose();
    });

    testWidgets('of several leaves one already back where it is', (
      tester,
    ) async {
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n$_c\n'});
      final controller = await _loaded(device);
      final [a, b, _] = controller.document!.entries;

      final both = controller.remove([a, b])!;
      expect(controller.remove([b]), isNull, reason: 'gone already');
      controller.restore(both);
      // A moved to the bottom, and only B gone again: A stays where it is
      // now, and B goes back to the second row, where it was.
      controller.move(0, 2);
      controller.remove([b]);
      expect(_keys(controller), [_c, _a]);
      controller.restore(both);

      expect(_keys(controller), [_c, _b, _a]);
      controller.dispose();
    });

    testWidgets('is the last edit until another, its own restore included', (
      tester,
    ) async {
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n$_c\n'});
      final controller = await _loaded(device);

      final first = controller.remove([controller.document!.entries[0]])!;
      expect(controller.isLastEdit(first), isTrue);
      controller.move(0, 1);
      expect(controller.isLastEdit(first), isFalse, reason: 'a move since');
      expect(controller.canRestore(first), isTrue, reason: "the bar's Undo");

      final second = controller.remove([controller.document!.entries[0]])!;
      controller.restore(second);
      expect(controller.isLastEdit(second), isFalse, reason: 'put back');
      controller.dispose();
    });

    testWidgets('puts a line back where it was', (tester) async {
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n$_c\n'});
      final controller = await _loaded(device);

      final removed = controller.remove([controller.document!.entries[1]])!;
      expect(_keys(controller), [_a, _c]);
      controller.restore(removed);
      expect(_keys(controller), [_a, _b, _c]);

      await tester.pump(_second);
      expect(device.count('replace'), 0, reason: 'nothing changed in the end');
      controller.dispose();
    });

    testWidgets('twice puts it back once', (tester) async {
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n'});
      final controller = await _loaded(device);

      final removed = controller.remove([controller.document!.entries[1]])!;
      controller.restore(removed);
      controller.restore(removed);

      expect(_keys(controller), [_a, _b]);
      controller.dispose();
    });

    testWidgets('after the list was read again does nothing', (tester) async {
      // The delete was dropped with the reload, which already shows the key;
      // putting it back again would list it twice.
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n'});
      final controller = await _loaded(device);

      final removed = controller.remove([controller.document!.entries[1]])!;
      device.writeBehind(_user, '$_a\n$_b\n$_c\n');
      await tester.pump(_second);
      expect(controller.reloadedAfterChange, isTrue);

      controller.restore(removed);
      expect(_keys(controller), [_a, _b, _c]);
      expect(controller.save, KeyDictSave.saved);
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
      device.failNext['readLarge $_system'] = noAnswer();
      final controller = await _loaded(device);

      await controller.loadBuiltIn();
      expect(controller.builtInFailure, KeyDictFailure.busy);
      expect(controller.builtIn, isNull);

      await controller.loadBuiltIn();
      expect(controller.builtInFailure, isNull);
      expect(controller.builtIn, [_a]);
      controller.dispose();
    });
  });
  group('the link', () {
    testWidgets('a save the link took down goes out once the Flipper answers '
        'again', (tester) async {
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n'});
      final controller = await _loaded(device);
      device.alive = false;
      controller.linkChanged(rpcReady: false);
      expect(controller.connected, isFalse);

      controller.move(1, 0);
      await tester.pump(_second);
      expect(controller.save, KeyDictSave.failed);
      expect(controller.saveFailure, KeyDictFailure.disconnected);

      // Back, and not answering requests yet.
      device.alive = true;
      controller.linkChanged(rpcReady: false);
      await tester.pump();
      expect(controller.connected, isTrue);
      expect(controller.save, KeyDictSave.failed);
      expect(device.count('replace'), 1, reason: 'not before it answers');

      controller.linkChanged(rpcReady: true);
      await tester.pump();
      expect(controller.save, KeyDictSave.saved);
      expect(device.text(_user), '$_b\n$_a\n');
      controller.dispose();
    });

    testWidgets('a request the link drops is the link going, though the '
        'session has not said so yet', (tester) async {
      // A request out when the radio goes fails at once; the session is torn
      // down after. Read as a refusal, it would never be sent again.
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n'});
      final controller = await _loaded(device);
      device.failNext['replace $_user'] = const FakeLinkDrop();
      controller.move(1, 0);
      await tester.pump(_second);
      expect(controller.saveFailure, KeyDictFailure.disconnected);

      controller.linkChanged(rpcReady: true);
      await tester.pump();
      expect(device.text(_user), '$_b\n$_a\n');
      controller.dispose();
    });

    testWidgets('a save the Flipper answered busy stays busy when the link '
        'goes', (tester) async {
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n'});
      final controller = await _loaded(device);
      device.failNext['replace $_user'] = noAnswer();
      controller.move(1, 0);
      await tester.pump(_second);

      device.alive = false;
      controller.linkChanged(rpcReady: false);
      expect(controller.saveFailure, KeyDictFailure.busy);
      controller.dispose();
    });

    testWidgets('a save refused for another reason waits for Retry', (
      tester,
    ) async {
      final device = FakeKeyDictDevice({_user: '$_a\n$_b\n'});
      final controller = await _loaded(device);
      device.failNext['replace $_user'] = noAnswer();
      controller.move(1, 0);
      await tester.pump(_second);
      expect(controller.saveFailure, KeyDictFailure.busy);

      controller.linkChanged(rpcReady: true);
      await tester.pump();
      expect(controller.save, KeyDictSave.failed);
      expect(device.count('replace'), 1);
      controller.dispose();
    });

    testWidgets('a read the link took down is read again once it is back', (
      tester,
    ) async {
      final device = FakeKeyDictDevice({_user: '$_a\n'})..alive = false;
      final controller = await _loaded(device);
      expect(controller.loadFailure, KeyDictFailure.disconnected);

      device.alive = true;
      controller.linkChanged(rpcReady: true);
      await tester.pump();
      expect(controller.load, KeyDictLoad.ready);
      expect(_keys(controller), [_a]);
      controller.dispose();
    });

    testWidgets('the built-in list the link took down is read again once it '
        'is back', (tester) async {
      final device = FakeKeyDictDevice({_user: '$_a\n', _system: '$_b\n'});
      final controller = await _loaded(device);
      device.alive = false;
      await controller.loadBuiltIn();
      expect(controller.builtInFailure, KeyDictFailure.disconnected);

      device.alive = true;
      controller.linkChanged(rpcReady: true);
      await tester.pump();
      expect(controller.builtIn, [_b]);
      controller.dispose();
    });

    testWidgets('a change of the link is told once', (tester) async {
      final device = FakeKeyDictDevice({_user: '$_a\n'});
      final controller = await _loaded(device);
      var told = 0;
      controller.addListener(() => told++);

      controller.linkChanged(rpcReady: true);
      expect(told, 0, reason: 'nothing changed');
      device.alive = false;
      controller.linkChanged(rpcReady: false);
      controller.linkChanged(rpcReady: false);
      expect(told, 1);
      expect(controller.connected, isFalse);
      controller.dispose();
    });
  });
  group('clean-up', () {
    // A, B, a lower A, C which the system dictionary has, a lower C, and a
    // line the Flipper skips.
    const file = '$_a\n$_b\n$_a\n$_c\n$_c\n  BAD\n';

    Future<KeyDictController> withSystem(FakeKeyDictDevice device) async {
      final controller = await _loaded(device);
      await controller.loadBuiltIn();
      return controller;
    }

    testWidgets('duplicates are every copy below the first', (tester) async {
      final controller = await withSystem(
        FakeKeyDictDevice({_user: file, _system: '$_c\n'}),
      );
      final plan = controller.planCleanUp(duplicates: true, inSystem: false);
      expect(plan.duplicates, {2, 4});
      expect(plan.inSystem, isEmpty);
      controller.dispose();
    });

    testWidgets('keys in the system dictionary are every copy of them, the '
        'lower ones duplicates when both are asked for', (tester) async {
      final controller = await withSystem(
        FakeKeyDictDevice({_user: file, _system: '$_c\n'}),
      );
      expect(
        controller.planCleanUp(duplicates: false, inSystem: true).inSystem,
        {3, 4},
      );
      final both = controller.planCleanUp(duplicates: true, inSystem: true);
      expect(both.duplicates, {2, 4});
      expect(both.inSystem, {3});
      controller.dispose();
    });

    testWidgets('keys in the system dictionary are none until it is read', (
      tester,
    ) async {
      final controller = await _loaded(
        FakeKeyDictDevice({_user: file, _system: '$_c\n'}),
      );
      expect(
        controller.planCleanUp(duplicates: false, inSystem: true).inSystem,
        isEmpty,
      );
      controller.dispose();
    });

    testWidgets('takes them out in one save, and leaves a line that is not a '
        'key', (tester) async {
      final device = FakeKeyDictDevice({_user: file, _system: '$_c\n'});
      final controller = await withSystem(device);

      final removed = controller.cleanUp(duplicates: true, inSystem: true)!;
      expect(removed.duplicates, {2, 4});
      expect(removed.inSystem, {3});
      await tester.pump(_second);

      expect(device.text(_user), '$_a\n$_b\n  BAD\n');
      expect(device.count('replace'), 1);
      controller.dispose();
    });

    testWidgets('refuses, and does nothing, while the list may not be '
        'edited', (tester) async {
      final device = FakeKeyDictDevice({_user: file});
      final controller = await _loaded(device);
      device.failNext['read $_user'] = noAnswer();
      await controller.reload();

      expect(controller.cleanUp(duplicates: true, inSystem: false), isNull);
      await tester.pump(_second);
      expect(device.count('replace'), 0);
      controller.dispose();
    });
  });
}
