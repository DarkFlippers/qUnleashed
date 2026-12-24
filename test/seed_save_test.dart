// Naming, writing and then clearing away the recovered remote.
//
// The name used to be generated and never shown, so the only way to get it
// wrong was to change `baseName`. It is now typed by the user, which adds two
// failures that did not exist: a name the storage layer cannot carry, and a
// name that is already somebody else's file. Both guards are in the controller
// rather than the page - the second one especially, because a caller that
// skipped it would destroy a file the user recorded by hand.
//
// The Flipper is `test/seed_fakes.dart`, which explains where it cuts in.
//
// What this cannot see: anything the page does. Every confirm dialog - and so
// the polarity of "Cancel means do not overwrite" and "Cancel means do not
// delete" - is `test/seed_page_test.dart`.
//
// It *can* now see `deleteCapture` refusing a listing whose link has died,
// which an earlier version of this comment said was impossible. That was true
// while the binding was taken after a write, because the fake's write pump
// ignores `connected`. The binding now comes from the listing, and the fake's
// list call ignores `connected` instead - so "listed, then unreachable" is
// constructible, and is tested below.
import 'dart:async';
import 'dart:convert';

import 'package:flipperlib/flipperlib.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/subghz/seed/seed_capture_format.dart';
import 'package:qunleashed/pages/tools/subghz/seed/seed_controller.dart';
import 'package:qunleashed/services/flipper_activity.dart';
import 'package:qunleashed/services/telemetry/scrub.dart';

import 'kept_lines.dart';
import 'seed_fakes.dart';

void main() {
  group('the name offered', () {
    test('is the generated one, without the extension', () async {
      final controller = await saveableSeedController(SeedFakeClient());
      expect(controller.suggestedName, 'Genius_A0DC9330');
    });

    test('is null when the recovery is not one that can be saved', () async {
      // Not "when there is no capture at all" - that short-circuits on the
      // capture and never exercises the canSave term this getter exists for.
      // The page reads it before opening the dialog.
      final controller = await openedSeedController(
        SeedFakeClient(),
        recoverer: UnverifiedRecoverer(),
      );
      await controller.search();
      expect(controller.canSave, isFalse);
      expect(controller.suggestedName, isNull);
    });
  });

  group('listing the capture folder', () {
    test('is a stage, so the toolbar can show it', () async {
      final controller = SeedController(client: SeedFakeClient());
      expect(controller.stage, SeedStage.idle);
      final inFlight = controller.refresh();
      expect(controller.stage, SeedStage.listing);
      await inFlight;
      expect(controller.stage, SeedStage.idle);
    });

    test('a folder that was never created is simply empty', () async {
      // The one failure that really is "nothing captured yet", and the
      // firmware says so by name rather than through an error string.
      final client = SeedFakeClient()
        ..listThrows = FlipperRpcStorageNotExistException(Main());
      final controller = SeedController(client: client);
      await controller.refresh();
      expect(controller.error, isNull);
      expect(controller.files, isEmpty);
      expect(controller.stage, SeedStage.idle);
    });

    test('a listing that failed is not reported as an empty folder', () async {
      // The page says "No captures on this Flipper" for an empty list and
      // tells the user to go record one. Saying that because an SD card was
      // busy sends them to re-record a remote they already captured.
      final client = SeedFakeClient()
        ..folder['one.txt'] = seedCaptureFixture
        ..listThrows = StateError('storage busy');
      final controller = SeedController(client: client);
      await controller.refresh();
      expect(controller.error, SeedFailure.listFailed);
      expect(controller.stage, SeedStage.idle);
    });

    test('and leaves the rows already on screen alone', () async {
      // They are still the last thing the device actually said.
      final client = SeedFakeClient()..folder['one.txt'] = seedCaptureFixture;
      final controller = SeedController(client: client);
      await controller.refresh();
      expect(controller.files, hasLength(1));

      client.listThrows = StateError('storage busy');
      await controller.refresh();
      expect(controller.files.map((f) => f.name), ['one.txt']);
    });

    test('a dead link is told apart from a live device that refused', () async {
      final client = SeedFakeClient()
        ..listThrows = StateError('link dropped')
        ..connected = false;
      final controller = SeedController(client: client);
      await controller.refresh();
      expect(controller.error, SeedFailure.disconnected);
    });
  });

  group('save', () {
    test('writes the chosen name, not the suggested one', () async {
      final client = SeedFakeClient();
      final controller = await saveableSeedController(client);
      await controller.save('front gate');

      expect(controller.error, isNull);
      expect(controller.savedTo, '/ext/subghz/front gate.sub');
      expect(client.writes.keys, ['/ext/subghz/front gate.sub']);
      // And it is the real file, so a save that wrote nothing - or wrote a
      // capture rather than a key file - is not read as success.
      expect(
        utf8.decode(client.writes.values.single),
        allOf(
          contains('Filetype: Flipper SubGhz Key File'),
          contains('Seed: 54 6A A4 4F'),
        ),
      );
    });

    test('refuses a name the rules reject, and says which failure', () async {
      // Its own member: "the Flipper refused this" is not true here, and it
      // leaves the user nothing to change.
      //
      // `calls` rather than `error` alone, because a write that was attempted
      // and failed also sets a failure - so the error cannot tell the guard
      // from its absence. A mutation run proved that: before the write pump
      // was faked, this passed with the guard replaced by `if (false)`.
      final client = SeedFakeClient();
      final controller = await saveableSeedController(client);
      client.calls.clear();
      recordKeptLines();

      await controller.save('bad gate?');

      expect(controller.error, SeedFailure.invalidName);
      expect(controller.savedTo, isNull);
      expect(
        client.calls,
        isEmpty,
        reason: 'nothing should have been sent to the device',
      );
      final line = keptAbout('[Seed] refused').single;
      expect(line, contains('bad gate?'));
      expect(Scrub.outbound(line), isNot(contains('bad')));
    });

    test('reports a write the device refused', () async {
      // The other half of the pair above: here the write *is* attempted and a
      // failure still has to come back, or the user presses Save, nothing
      // happens, and the button is still there.
      final client = SeedFakeClient()..writeThrows = StateError('card full');
      final controller = await saveableSeedController(client);

      await controller.save('garage');

      expect(controller.error, SeedFailure.saveFailed);
      expect(controller.savedTo, isNull);
      expect(client.calls, contains('write(/ext/subghz/garage.sub)'));
    });

    test('neither writes nor throws for a result canSave refuses', () async {
      // `render` refuses an outcome that is not `found` and dereferences the
      // seed. Before this guard the throw escaped the task and landed in a
      // discarded future as an `[uncaught]` naming no operation, leaving the
      // page exactly as it was.
      final client = SeedFakeClient();
      final controller = await openedSeedController(
        client,
        recoverer: UnverifiedRecoverer(),
      );
      await controller.search();
      expect(
        controller.canSave,
        isFalse,
        reason: 'fixture must not be saveable',
      );
      client.calls.clear();

      await controller.save('garage');

      expect(client.calls, isEmpty);
      expect(controller.savedTo, isNull);
    });

    test(
      'says a save is in flight, so a second press cannot start one',
      () async {
        // savedTo cannot answer this: it is set only once the write has landed,
        // so between the stat and the last frame it is still null.
        final controller = await saveableSeedController(SeedFakeClient());
        expect(controller.saving, isFalse);
        final inFlight = controller.save('garage');
        expect(controller.saving, isTrue);
        await inFlight;
        expect(controller.saving, isFalse);
      },
    );

    // The app's own update closes the app, so it asks first while a file is
    // being written to the Flipper (#549). Read from inside the write, because
    // a count read only once the save has ended is empty with the counting
    // gone too. A file transfer and not key recovery: the search that found
    // the seed is over, and what is left to lose is a half-written file.
    test('counts as a file transfer while it writes', () async {
      final client = SeedFakeClient();
      final controller = await saveableSeedController(client);
      final during = <List<FlipperWork>>[];
      client.onWrite = () => during.add(client.activity.running);

      await controller.save('garage');

      expect(controller.savedTo, '/ext/subghz/garage.sub');
      expect(during, isNotEmpty, reason: 'the save has to reach the Flipper');
      expect(during, everyElement([FlipperWork.fileTransfer]));
      expect(client.activity.running, isEmpty);
    });

    test('stops counting once a refused one has ended', () async {
      final client = SeedFakeClient();
      final controller = await saveableSeedController(client);
      final during = <List<FlipperWork>>[];
      client
        ..writeThrows = StateError('card full')
        ..onWrite = () => during.add(client.activity.running);

      await controller.save('garage');

      expect(controller.error, SeedFailure.saveFailed);
      expect(during, isNotEmpty);
      expect(during, everyElement([FlipperWork.fileTransfer]));
      expect(client.activity.running, isEmpty);
    });
  });

  group('refusing to clobber', () {
    test('a standing file stops the write and names itself', () async {
      final client = SeedFakeClient()..existing.add('/ext/subghz/garage.sub');
      final controller = await saveableSeedController(client);

      await controller.save('garage');

      expect(controller.error, SeedFailure.nameTaken);
      expect(controller.savedTo, isNull);
      expect(
        client.writes,
        isEmpty,
        reason: 'the standing file must still be the one on the device',
      );
    });

    test('and replace: true is the answer to it', () async {
      final client = SeedFakeClient()..existing.add('/ext/subghz/garage.sub');
      final controller = await saveableSeedController(client);
      await controller.save('garage');

      await controller.save('garage', replace: true);

      expect(controller.error, isNull);
      expect(controller.savedTo, '/ext/subghz/garage.sub');
      expect(client.writes.keys, ['/ext/subghz/garage.sub']);
    });

    test('a free path is not a collision', () async {
      // The firmware refuses the stat rather than answering an empty one, so
      // the ordinary case arrives as an exception. Reading that as "taken"
      // would put a replace prompt in front of every first save.
      final controller = await saveableSeedController(SeedFakeClient());
      await controller.save('garage');
      expect(controller.error, isNull);
      expect(controller.savedTo, isNotNull);
    });

    test('a stat that went unanswered is its own failure', () async {
      // Not "free". The page has to say something different about a file it
      // has not seen than about one it has - and proceeding silently would
      // destroy a `.sub` the user recorded by hand, reported in success
      // colours, with one warn line as the only trace.
      final client = SeedFakeClient()..statThrows = StateError('link busy');
      final controller = await saveableSeedController(client);

      await controller.save('garage');

      expect(controller.error, SeedFailure.nameUnchecked);
      expect(client.writes, isEmpty);
    });

    test('the stat asks about the name it was given', () async {
      final client = SeedFakeClient();
      final controller = await saveableSeedController(client);
      await controller.save('something_else');
      expect(client.calls, contains('stat(/ext/subghz/something_else.sub)'));
    });
  });

  group('deleting a capture', () {
    test('is offered for any listed file, solved or not', () async {
      final controller = await openedSeedController(SeedFakeClient());
      expect(
        controller.canDeleteCaptures,
        isTrue,
        reason: 'a listed capture is deletable whether or not it was solved',
      );
    });

    test('removes the file and drops it from the list', () async {
      final client = SeedFakeClient();
      final controller = await saveableSeedController(client);
      await controller.save('garage');

      await controller.deleteCapture(controller.files.single);

      expect(client.calls, contains('delete($seedCaptureDir/one.txt)'));
      expect(client.folder, isEmpty);
      expect(controller.files, isEmpty);
      expect(controller.openedFile, isNull);
      expect(controller.error, isNull);
    });

    test('drops only the row it deleted', () async {
      // The row removal is the only thing that updates the list now - there is
      // no re-listing round trip behind it to cover for a filter that takes
      // out too much.
      final client = SeedFakeClient()
        ..folder['one.txt'] = seedCaptureFixture
        ..folder['two.txt'] = seedCaptureFixture;
      final controller = await openedSeedController(client, open: 'one.txt');
      await controller.search();
      await controller.save('garage');

      await controller.deleteCapture(
        controller.files.firstWhere((f) => f.name == 'one.txt'),
      );

      expect(controller.files.map((f) => f.name), ['two.txt']);
    });

    test('deletes a capture this session never opened or solved', () async {
      // The point of #269. The offer used to be reachable only from the prompt
      // that followed a save, so every capture taken before that shipped - and
      // every one whose remote was recovered on an earlier run - could not be
      // tidied away here at all, which is the folder-fills-up problem the
      // feature exists for.
      final client = SeedFakeClient()
        ..folder['one.txt'] = seedCaptureFixture
        ..folder['two.txt'] = seedCaptureFixture;
      final controller = SeedController(client: client);
      addTearDown(controller.dispose);
      await controller.refresh();

      await controller.deleteCapture(
        controller.files.firstWhere((f) => f.name == 'two.txt'),
      );

      expect(controller.error, isNull);
      expect(client.folder.keys, ['one.txt']);
      expect(controller.files.map((f) => f.name), ['one.txt']);
    });

    test('survives a re-search of the same capture', () async {
      // The regression #264 shipped: `search` clears `savedTo`, and while the
      // delete was gated on it a second search silently took the offer away.
      // Clearing it is still right - the new result is not the saved one - so
      // what this pins is that the delete no longer depends on it.
      final client = SeedFakeClient();
      final controller = await saveableSeedController(client);
      await controller.save('garage');
      await controller.search();

      expect(controller.savedTo, isNull, reason: 'the new result is unsaved');
      await controller.deleteCapture(controller.files.single);

      expect(controller.error, isNull);
      expect(client.folder, isEmpty);
    });

    test('refuses a path the listing does not name', () async {
      // The guard is "the device said this exists", not "the caller asked
      // nicely". Whether the user wants it gone was the dialog's question.
      final client = SeedFakeClient();
      final controller = await openedSeedController(client);
      client.calls.clear();

      await controller.deleteCapture((
        path: '$seedCaptureDir/ghost.txt',
        name: 'ghost.txt',
        size: 1,
      ));

      expect(client.calls, isEmpty);
      expect(client.folder, contains('one.txt'));
    });

    test('says so when the device refuses, and stays retryable', () async {
      // A capture that silently stays in the list looks undeleted for no
      // stated reason, and the row has to survive so it can be asked again.
      final client = SeedFakeClient()..deleteThrows = StateError('read only');
      final controller = await saveableSeedController(client);
      await controller.save('garage');
      // A refusal leaves the file where it was, which is what makes this a
      // refusal rather than a lost acknowledgement: the verification stat has
      // to find it still there.
      client.existing.add('$seedCaptureDir/one.txt');

      await controller.deleteCapture(controller.files.single);

      expect(controller.error, SeedFailure.deleteFailed);
      expect(controller.files.map((f) => f.name), ['one.txt']);
      expect(controller.canDeleteCaptures, isTrue);
    });

    test('says so when the file survives a delete the device took', () async {
      // An ACK is not the file being gone. Without the stat behind it the row
      // would vanish while the capture stayed on the device, and the folder
      // would go on filling up with the list insisting it had not.
      final client = SeedFakeClient();
      final controller = await openedSeedController(client);
      // The fake answers a stat from `existing`, so naming the capture path
      // there is a device that reports the file after accepting the delete.
      client.existing.add('$seedCaptureDir/one.txt');

      await controller.deleteCapture(controller.files.single);

      expect(client.calls, contains('delete($seedCaptureDir/one.txt)'));
      expect(controller.error, SeedFailure.deleteFailed);
      expect(controller.files.map((f) => f.name), [
        'one.txt',
      ], reason: 'the row must not vanish while the device still has the file');
    });

    test('treats a lost acknowledgement as the delete it was', () async {
      // The ambiguous case, and why the catch asserts nothing: a timeout or a
      // dropped link may have carried the delete and lost only the ACK. The
      // stat then finds the file absent, so saying the delete failed would
      // send the user looking for a capture that is not there.
      final client = SeedFakeClient()
        ..deleteThrows = TimeoutException('no answer');
      final controller = await openedSeedController(client);

      await controller.deleteCapture(controller.files.single);

      expect(controller.error, isNull);
      expect(controller.files, isEmpty);
    });

    test('says the Flipper is gone rather than blaming the delete', () async {
      // `deleteFailed` asks the user to retry. A link that is not there asks
      // them to reconnect, which is a different thing to do next - the same
      // distinction `_refresh` makes.
      final client = SeedFakeClient()..deleteThrows = StateError('link down');
      final controller = await openedSeedController(client);
      client.existing.add('$seedCaptureDir/one.txt');
      client.connected = false;

      await controller.deleteCapture(controller.files.single);

      expect(controller.error, SeedFailure.disconnected);
      expect(controller.files, hasLength(1));
    });

    test('a capture already gone is not reported as a failure', () async {
      // Rows outlive the folder by design: `_refresh`'s catch leaves them
      // standing, and the user can delete a capture from the Flipper's own
      // browser. Telling them it survived is the one claim certainly false
      // here.
      final client = SeedFakeClient();
      final controller = await openedSeedController(client);
      client.folder.clear();

      await controller.deleteCapture(controller.files.single);

      expect(controller.error, isNull);
      expect(controller.files, isEmpty);
    });

    test('refuses when the link the rows were listed over has gone', () async {
      // The guard an earlier version of this file called untestable. The fake
      // answers a listing whether or not it is connected, so a list taken
      // while disconnected yields rows whose binding is already dead.
      final client = SeedFakeClient()
        ..folder['one.txt'] = seedCaptureFixture
        ..connected = false;
      final controller = SeedController(client: client);
      addTearDown(controller.dispose);
      await controller.refresh();
      expect(controller.files, hasLength(1), reason: 'the list answered');
      expect(controller.canDeleteCaptures, isFalse);
      client.calls.clear();

      await controller.deleteCapture(controller.files.single);

      expect(controller.error, SeedFailure.listingStale);
      expect(client.calls, isEmpty, reason: 'no delete may be sent');
      expect(controller.files, hasLength(1));
    });

    test('refuses a second delete while the first is in flight', () async {
      // Two round trips now, so the window is wide enough to tap twice.
      // Without this both passed the row check - the row is only dropped at
      // the end - and the second came back "already gone", which used to be
      // reported as a failure for a file that was in fact deleted.
      final client = SeedFakeClient();
      final controller = await openedSeedController(client);
      final file = controller.files.single;

      final first = controller.deleteCapture(file);
      final second = controller.deleteCapture(file);
      await Future.wait([first, second]);

      expect(client.calls.where((c) => c.startsWith('delete(')), hasLength(1));
      expect(controller.files, isEmpty);
    });

    test('tells the user when a removal could not be confirmed', () async {
      // A stat nobody answered is not evidence against the ACK. Reporting a
      // failure here would tell the user a delete that worked had not, and
      // leave a row for a file that is gone.
      final client = SeedFakeClient();
      final controller = await openedSeedController(client);
      client.statThrows = StateError('link busy');

      await controller.deleteCapture(controller.files.single);

      expect(controller.error, isNull, reason: 'nothing failed');
      expect(controller.files, isEmpty);
      expect(
        controller.deleteUnconfirmed,
        isTrue,
        reason: 'the row went on the ACK alone, and the page has to say so',
      );
    });

    test('notifies when the link changes so the icons follow', () async {
      // `isAlive` moves outside this ChangeNotifier, so without the
      // subscription the delete icons stayed enabled after a drop and dead
      // after a reconnect until some unrelated rebuild.
      final client = SeedFakeClient()..folder['one.txt'] = seedCaptureFixture;
      final controller = SeedController(client: client);
      addTearDown(controller.dispose);
      await controller.refresh();
      var notifications = 0;
      controller.addListener(() => notifications++);

      client.announceLink();
      await Future<void>.delayed(Duration.zero);

      expect(notifications, greaterThan(0));
    });
  });
}
