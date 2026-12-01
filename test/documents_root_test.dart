// Where the app's folder goes when the obvious place will not hold it.
//
// QUNLEASHED-5 / #514. Three Windows installs could not create
// `Documents\qUnleashed`, and because every path in `paths.dart` hangs off
// that one directory, every storage feature on those machines failed -
// `PathNotFoundException ... errno = 2` out of whatever the user had tapped.
// #435 had already made Windows *ask* where Documents is instead of assuming
// `%USERPROFILE%\Documents`, which was right and not enough: it returned one
// path and the caller had to live with it.
//
// So resolution is now a chain, and a candidate wins only by holding a
// directory. These cases are about the chain: that a candidate which cannot
// take a child is rejected rather than fatal, that the next one is tried, that
// the order is the one `_candidates` documents, and that what the walk found
// is recorded rather than re-derived by whoever needs it later.
//
// `documents_root_fakes.dart` has the fixture and says what is real about it
// and what is a seam. `storage_root_notice_test.dart` has the notice.
//
// ## What no case here covers
//
//  * **That Android and iOS do not fall back.** `_mayFallBack` reads
//    `io.Platform`, which on a test runner is always the host desktop, so a
//    case for it would be vacuous on CI - which this repository treats as
//    worse than no case. It matters: a fallback on Android would answer a
//    revocable `MANAGE_EXTERNAL_STORAGE` denial by moving the user's keys into
//    a folder their file manager cannot see, and then the grant would arrive
//    and the app would still be in the wrong place. The manual check is an
//    Android device with storage access refused: Archive and Settings →
//    Storage should show the permission notice, not the folder notice.
//  * **The shape of each platform's candidate list** - that Windows yields
//    `[known folder, %USERPROFILE%\Documents]` in that order, and the others
//    one entry. `debugUseDocumentsCandidates` replaces exactly that function,
//    because no test can make `SHGetKnownFolderPath` fail on a ubuntu runner;
//    `windows_documents_path_test.dart` covers its two branches directly.
import 'dart:io' as io;

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/logging.dart';
import 'package:qunleashed/services/permissions/permission.dart';
import 'package:qunleashed/services/storage/documents_root.dart';
import 'package:qunleashed/services/storage/permissions.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'documents_root_fakes.dart';
import 'kept_lines.dart';
import 'unopenable_prefs.dart';

void main() {
  late io.Directory tmp;

  setUp(() {
    recordKeptLines();
    SharedPreferences.setMockInitialValues({});
    tmp = useTempRoot();
  });

  tearDown(() => debugUseDocumentsCandidates(null));

  io.Directory usable(String name) => usableUnder(tmp, name);
  io.Directory blocked(String name) => blockedUnder(tmp, name);

  /// Puts a support folder behind the chain and returns it.
  io.Directory withFallback() {
    final support = usable('Support');
    useStubPathProvider(StubPathProvider(support: support.path));
    return support;
  }

  test('a Documents folder that cannot take a child is not the end', () async {
    // The (i)/(ii) ambiguity in #514, settled by not needing to know which.
    // Whether the known-folder call failed and the `%USERPROFILE%` guess is
    // the broken entry, or the known-folder call answered the broken entry
    // itself, the chain is the same: reject it and try the next.
    final good = usable('Second');
    debugUseDocumentsCandidates([blocked('First'), good]);

    final root = await resolveDocumentsRoot();

    expect(root.kind, DocumentsRootKind.documents);
    expect(root.directory.path, appFolderIn(good));
    expect(await root.directory.exists(), isTrue);
    expect(
      root.isUnexpected,
      isFalse,
      reason:
          'the second Documents folder is still Documents - there is nothing '
          'to tell the user about',
    );
  });

  test('names the candidate it rejected, and which kind it was', () async {
    final rejected = blocked('First');
    debugUseDocumentsCandidates([rejected, usable('Second')]);

    await resolveDocumentsRoot();

    final said = keptAbout('cannot hold the app folder');
    expect(said, hasLength(1));
    expect(said.first, contains(rejected.path));
    expect(
      said.first,
      contains('documents folder'),
      reason:
          'which candidate failed is the thing #514 could not tell from a '
          'report, because nothing said which branch produced the path',
    );
  });

  test('says a rejected candidate once, however often it is asked', () async {
    // `appDocumentsDirectory` runs on every file operation and the resolution
    // memo holds a *success* only, so a machine where the first candidate
    // always fails resolves again per operation. Without the say-once bound
    // that is a log line per file operation - ADR 0013 section 5, where one
    // looping site became 94 % of a release's volume and the burst
    // client-discarded two of every three real errors.
    debugUseDocumentsCandidates([blocked('First')]);
    useStubPathProvider(StubPathProvider());

    for (var i = 0; i < 3; i++) {
      if (i > 0) {
        // A deliberate break in `LogService`'s consecutive-duplicate fold,
        // and the reason the counts below mean anything. `_isNewLine` drops a
        // *consecutive* identical body, so three unbroken copies of the
        // rejection line would reach the sink as one and `hasLength(1)` would
        // pass with the bound deleted - CLAUDE.md's named trap, and the shape
        // four tests in this repository have already shipped.
        LogService.warn('[Paths] (attempt $i)');
      }
      await expectLater(resolveDocumentsRoot(), throwsA(isA<Object>()));
    }

    expect(
      keptAbout('(attempt'),
      hasLength(2),
      reason: 'the fold-breakers themselves ran, or the counts are a fold',
    );
    expect(keptAbout('cannot hold the app folder'), hasLength(1));
    expect(
      keptAbout('no application support folder either'),
      hasLength(1),
      reason:
          'and the same bound covers the support read, which _candidates '
          're-enters on every one of those resolutions',
    );
  });

  test('a key is not spent on a line nobody received', () async {
    // The say-once bound latches only once the line has actually gone out, and
    // this is the case that holds it. `LogService.caught` is `console: infoOn`
    // and `_announce` returns silently while `keptSink` is null - which it is
    // whenever the diagnostics switch is off, i.e. for every user who never
    // turned it on. Latching first spends the key on a line nobody received,
    // so turning reporting on mid-session would buy permanent silence.
    //
    // Not a hypothetical: flipperlib's `Log.warnOnce` carries the same guard,
    // and its doc records five hand-rolled copies in `transport/ble/linux.dart`
    // that every one of them had this bug. #509 is porting that mechanism up.
    debugUseDocumentsCandidates([blockedUnder(tmp, 'First')]);
    useStubPathProvider(StubPathProvider());

    // Reporting off. `recordKeptLines` in `setUp` installed the sink, so this
    // takes it off rather than pretending it was never there.
    final sink = LogService.keptSink;
    LogService.keptSink = null;
    await expectLater(resolveDocumentsRoot(), throwsA(isA<Object>()));

    // The user turns reporting on. Deliberately **without**
    // `debugForgetDocumentsRoot`, which would clear the ledger and mask the
    // whole point; the resolution re-runs because a failure is not memoised.
    LogService.keptSink = sink;
    await expectLater(resolveDocumentsRoot(), throwsA(isA<Object>()));

    expect(
      keptAbout('cannot hold the app folder'),
      hasLength(1),
      reason:
          'the line arrives on the first resolution after the sink appears. '
          'Latching before the line goes out makes this empty, for the life '
          'of the process',
    );
  });

  test('falls back to the support folder, and says so at warning', () async {
    final support = withFallback();
    debugUseDocumentsCandidates([blocked('Documents')]);

    final root = await resolveDocumentsRoot();

    expect(root.kind, DocumentsRootKind.fallback);
    expect(root.directory.path, appFolderIn(support));
    expect(await root.directory.exists(), isTrue);
    expect(root.remembered, isFalse, reason: 'the launch that found it');
    expect(
      root.isUnexpected,
      isTrue,
      reason: 'the user has to be told where their files went',
    );

    final said = keptAbout('[Paths] keeping files in');
    expect(said, hasLength(1));
    expect(said.first, contains(support.path));
    expect(
      keptLevelOf(said.first),
      KeptLevel.warning,
      reason:
          'the one warn in that file: a state the user is now living in that '
          'the app cannot fix by itself',
    );
  });

  test(
    'remembers the fallback, so Documents coming back does not split the files',
    () async {
      final support = withFallback();
      debugUseDocumentsCandidates([blocked('Documents')]);
      expect((await resolveDocumentsRoot()).kind, DocumentsRootKind.fallback);

      // The next launch, with Documents working again: OneDrive signed back
      // in, or the drive reconnected.
      debugForgetDocumentsRoot();
      clearKeptLines();
      debugUseDocumentsCandidates([usable('DocumentsBack')]);

      final root = await resolveDocumentsRoot();

      expect(
        root.kind,
        DocumentsRootKind.fallback,
        reason:
            'the keys and dumps are in the fallback; preferring Documents '
            'here would leave the user with half their files in each',
      );
      expect(root.directory.path, appFolderIn(support));
      expect(
        root.remembered,
        isTrue,
        reason:
            'and the record says Documents was never tried, which is what '
            'stops a line or a sentence claiming that none would hold one',
      );
      expect(
        keptAbout('[Paths] keeping files in'),
        isEmpty,
        reason:
            'this launch says nothing. `warn` alerts, and continuing in the '
            'fallback is a steady state rather than a failed operation - one '
            'alert per launch for the life of an install is the kind nobody '
            'can act on',
      );
    },
  );

  test('a choice forgets the fallback, so Documents is tried again', () async {
    // The survivor of a mutation run, and the fix for a review finding that
    // nothing else holds. Left set, `usedFallback` keeps the support folder
    // ahead of Documents for ever - so a chosen folder that later fails skips
    // Documents entirely, lands back on the fallback, and the notice then
    // reads "qUnleashed could not use the Documents folder" about a Documents
    // folder that is working. The user goes and diagnoses the wrong thing.
    //
    // The case below does not catch this: it never arrives in the fallback,
    // so the flag is false either way and the chain reaches Documents whether
    // or not a choice clears it. Arriving there first is the arrangement.
    withFallback();
    debugUseDocumentsCandidates([blocked('Documents')]);
    expect((await resolveDocumentsRoot()).kind, DocumentsRootKind.fallback);

    await chooseDocumentsRoot(blocked('Picked'));
    debugUseDocumentsCandidates([usable('DocumentsBack')]);

    final root = await resolveDocumentsRoot();

    expect(
      root.kind,
      DocumentsRootKind.documents,
      reason:
          'the continuity that flag protects is spent the moment the user '
          'picks, because choosing moves nothing - so what is left of it is a '
          'preference for a folder the user has replaced',
    );
  });

  test('a folder the user picked losing is recorded on the root', () async {
    // Two claims, and the second is a hole the first version of this had. The
    // app landing somewhere perfectly ordinary is not the same as its being
    // where the user said: a user picks a folder, the drive is gone a week
    // later, the chain falls through to a healthy Documents - and with
    // `isUnexpected` keyed on `kind` alone, nothing is drawn and their choice
    // has been dropped with only a log line nobody reads.
    final documents = usable('Documents');
    withFallback();
    debugUseDocumentsCandidates([documents]);
    await chooseDocumentsRoot(blocked('Picked'));

    final root = await resolveDocumentsRoot();

    expect(root.kind, DocumentsRootKind.documents);
    expect(root.directory.path, appFolderIn(documents));
    expect(root.choiceLost, isTrue);
    expect(
      root.isUnexpected,
      isTrue,
      reason: 'so the notice draws, over a folder that is not the chosen one',
    );

    final said = keptAbout('cannot hold the app folder');
    expect(said, hasLength(1));
    expect(said.first, contains('chosen folder'));
    expect(
      keptLevelOf(said.first),
      KeptLevel.caught,
      reason:
          'one rule for the whole file, and it is ADR 0013 section 5: the '
          'level is the audience. A losing candidate is the chain working, '
          'and when the loser was the pick the user is told at once on screen '
          '- so a warn would alert a developer about a read-only USB stick '
          'the user has already seen and can retry',
    );
  });

  test('a folder the user picked wins, and is nothing to report', () async {
    withFallback();
    debugUseDocumentsCandidates([blocked('Documents')]);
    // Arrive in the fallback first, so the choice has to beat a remembered
    // one and not just a broken Documents.
    expect((await resolveDocumentsRoot()).kind, DocumentsRootKind.fallback);

    final chosen = usable('Chosen');
    await chooseDocumentsRoot(chosen);

    final root = await resolveDocumentsRoot();

    expect(root.kind, DocumentsRootKind.chosen);
    expect(root.directory.path, appFolderIn(chosen));
    expect(root.choiceLost, isFalse);
    expect(
      root.isUnexpected,
      isFalse,
      reason:
          'a folder the user picked is not news to them, which is the whole '
          'reason chosen and fallback are different kinds',
    );
  });

  test('throws the real error when nothing will hold the folder', () async {
    final rejected = blocked('Documents');
    debugUseDocumentsCandidates([rejected]);
    useStubPathProvider(StubPathProvider());

    await expectLater(
      resolveDocumentsRoot(),
      throwsA(
        isA<io.FileSystemException>()
            // The OS's own error and not one invented at the end of the
            // chain. `_resolveOnce` has a `FileSystemException` of its own for
            // the case where there was nothing to try at all, and a mutation
            // that throws it here instead would still be a
            // `FileSystemException` - so the `osError` is what tells them
            // apart.
            .having((e) => e.osError, 'osError', isNotNull)
            .having((e) => e.path, 'path', rejected.parent.path),
      ),
      reason:
          'the throw is the contract every caller already handles, and it '
          'carries what the OS said rather than something invented here',
    );
  });

  test('does not cache a failure', () async {
    // On Android the failure is a permission the user can still grant from
    // system settings, and on desktop a disconnected drive can come back.
    // Cached, the first launch would outlive its cause for the whole process.
    debugUseDocumentsCandidates([blocked('Documents')]);
    useStubPathProvider(StubPathProvider());
    await expectLater(resolveDocumentsRoot(), throwsA(isA<Object>()));

    final good = usable('Later');
    debugUseDocumentsCandidates([good]);

    expect((await resolveDocumentsRoot()).directory.path, appFolderIn(good));
  });

  test('an empty support path is not treated as a folder', () async {
    // `io.Directory('')` reaches `pathJoin` as a relative path, so the app
    // would create `qUnleashed` beside its own executable and write the
    // user's keys there. `_windowsDocumentsDirectory` guards its own answer
    // for this; the support folder is the other way in.
    debugUseDocumentsCandidates([blocked('Documents')]);
    useStubPathProvider(StubPathProvider(support: ''));

    await expectLater(resolveDocumentsRoot(), throwsA(isA<Object>()));

    expect(
      io.Directory('qUnleashed').existsSync(),
      isFalse,
      reason: 'relative to the process working directory, which is the repo',
    );
  });

  test('a stored preference of the wrong type is named, once', () async {
    // `shared_preferences` reads are per-key casts over an already-open store,
    // so one wrong-typed value throws from the getter while every other key
    // reads fine. Read key by key, each needed its own catch and its own
    // say-once bound - and a single shared bound then meant a failing read of
    // one key silenced the *different* sentence the other's failure should
    // have printed. `PrefsReader` reads both in one pass and says once what
    // the whole read ignored, which is what `permissions/center.dart` does and
    // for the same reason.
    SharedPreferences.setMockInitialValues({
      'storage.documents.root': 7,
      'storage.documents.fallback_used': 'yes',
    });
    final documents = usable('Documents');
    debugUseDocumentsCandidates([documents]);

    final root = await resolveDocumentsRoot();

    expect(
      root.directory.path,
      appFolderIn(documents),
      reason:
          'the store never throws out of here: a resolution that rejected '
          'would take out every storage feature over one bad preference',
    );
    final said = keptAbout('ignored');
    expect(said, hasLength(1));
    expect(said.first, contains('storage.documents.root'));
    expect(
      said.first,
      contains('storage.documents.fallback_used'),
      reason:
          'both keys, in one line - the point of reading them together is '
          'that a bad first key does not cost the second its report',
    );
  });

  test('a store that will not open is said once, not per launch', () async {
    // Nothing caches a failed read, so `_candidates` asks again on every
    // re-resolution and resolution re-runs per file operation. Same ADR 0013
    // section 5 bound as the chain's own lines, through the same ledger.
    useUnopenablePrefs();
    debugUseDocumentsCandidates([blocked('Documents')]);
    useStubPathProvider(StubPathProvider());

    for (var i = 0; i < 3; i++) {
      if (i > 0) LogService.warn('[Paths] (try $i)');
      await expectLater(resolveDocumentsRoot(), throwsA(isA<Object>()));
    }

    expect(keptAbout('(try'), hasLength(2));
    expect(keptAbout('preferences unreadable'), hasLength(1));
  });

  test('the override is honoured after a real resolution', () async {
    // Pins the one ordering `debugUseDocumentsRoot`'s own doc rests on: the
    // override is read *ahead* of the memo. Swapping those two lines survives
    // the rest of the suite, because `debugForgetDocumentsRoot` clears the
    // memo before every test, so nothing else would ever see a filled one.
    debugUseDocumentsCandidates([usable('Documents')]);
    expect((await resolveDocumentsRoot()).kind, DocumentsRootKind.documents);

    final scratch = usable('Scratch');
    debugUseDocumentsRoot(scratch);
    addTearDown(() => debugUseDocumentsRoot(null));

    final root = await resolveDocumentsRoot();

    expect(root.directory.path, appFolderIn(scratch));
    expect(
      root.isUnexpected,
      isFalse,
      reason:
          'nothing else asserts what the override branch answers, and if it '
          'ever came back unexpected then all ten files that install a '
          'scratch root would draw the storage notice on every screen they '
          'mount',
    );
  });

  test('re-reads the storage permission on every call', () async {
    // #351's contract, and the one thing the resolution memo could quietly
    // break: the status is re-read on every call so a grant made later is
    // seen at once. The permission call therefore lives in
    // `appDocumentsDirectory`, outside the memo - and a mutation that moves it
    // inside `resolveDocumentsRoot` leaves this file the only thing that
    // notices.
    debugUseDocumentsCandidates([usable('Documents')]);
    final outcomes = <PermissionOutcome>[];
    reportStoragePermissionTo(outcomes.add);

    await appDocumentsDirectory();
    await appDocumentsDirectory();
    await appDocumentsDirectory();

    expect(
      outcomes,
      hasLength(3),
      reason:
          'the folder is resolved once and the permission is read three '
          'times; one report means the read moved inside the memo',
    );
  });
}
