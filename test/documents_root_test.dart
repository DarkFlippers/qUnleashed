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
// the order is the one `_candidates` documents, and that a fallback is said
// once and remembered.
//
// ## What is real here and what is a seam
//
// The failure is **real**: every "broken" candidate below is a directory whose
// parent is a file, so `create(recursive: true)` genuinely fails and the chain
// is exercised by a refusal the OS made rather than a stubbed one.
//
// It is not the *same* refusal. A probe against Dart 3.13.1 on Windows settled
// what the production fault is and is not: a `Documents` that is merely absent
// is created by the recursive flag and never fails at all; a file in its place
// answers `PathExistsException`; and only an entry that exists and cannot be
// entered - a dangling junction, a OneDrive placeholder whose sync root is
// gone - answers the `PathNotFoundException` that QUNLEASHED-5 reports. That
// last state cannot be built portably from a test, and the chain does not read
// the errno, so what is covered is the branch and not the cause.
//
// The cases here assert the exception *type*, never a number: the file-in-the
// -way refusal is `ERROR_ALREADY_EXISTS` (183) on Windows and `EEXIST` (17) on
// the ubuntu runner, so a number would be a platform claim dressed up as a
// portable one.
//
// The *candidate list* is a seam, through `debugUseDocumentsCandidates`. The
// interesting entry is `SHGetKnownFolderPath`'s answer and no test can make
// Windows fail on a ubuntu runner, which is the same reason
// `windows_documents_path_test.dart` goes through
// `debugWindowsDocumentsDirectory`.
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
//  * **The notice itself.** `storage_root_notice_test.dart` has that.
import 'dart:io' as io;

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:qunleashed/services/logging.dart';
import 'package:qunleashed/services/permissions/permission.dart';
import 'package:qunleashed/services/storage/documents_root.dart';
import 'package:qunleashed/services/storage/permissions.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'kept_lines.dart';

/// Answers [support] for the application support folder and nothing else.
///
/// The last candidate in the chain. A bare `PathProviderPlatform` answers null
/// for it, which `path_provider` turns into
/// `MissingPlatformDirectoryException` - so "no fallback at all" is the
/// default here and a case that wants one says so.
class _Support extends PathProviderPlatform {
  _Support(this.support);

  final String? support;

  @override
  Future<String?> getApplicationSupportPath() async => support;
}

void main() {
  late io.Directory tmp;

  setUp(() async {
    recordKeptLines();
    SharedPreferences.setMockInitialValues({});
    tmp = await io.Directory.systemTemp.createTemp('qdocroot');
  });

  final original = PathProviderPlatform.instance;
  tearDown(() async {
    PathProviderPlatform.instance = original;
    debugUseDocumentsCandidates(null);
    try {
      await tmp.delete(recursive: true);
    } catch (_) {
      // A Windows runner can hold a handle open for a moment after the last
      // write. The folder is under the system temp directory either way.
    }
  });

  /// A directory that cannot be created, because its parent is a file.
  ///
  /// The real failure, not a stub of one. `create(recursive: true)` walks up
  /// to the parent, finds something that is not a directory, and fails.
  io.Directory blocked(String name) {
    final file = io.File('${tmp.path}${io.Platform.pathSeparator}$name');
    file.writeAsStringSync('not a folder');
    return io.Directory('${file.path}${io.Platform.pathSeparator}Documents');
  }

  io.Directory usable(String name) {
    final dir = io.Directory('${tmp.path}${io.Platform.pathSeparator}$name');
    dir.createSync(recursive: true);
    return dir;
  }

  String appFolderIn(io.Directory parent) =>
      '${parent.path}${io.Platform.pathSeparator}$kAppDocumentsFolderName';

  test(
    'a Documents folder that cannot take a child is not the end of it',
    () async {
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
    },
  );

  test('names the candidate it rejected', () async {
    final rejected = blocked('First');
    debugUseDocumentsCandidates([rejected, usable('Second')]);

    await resolveDocumentsRoot();

    final said = keptAbout('cannot hold the app folder');
    expect(said, hasLength(1));
    expect(
      said.first,
      contains(rejected.path),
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
    PathProviderPlatform.instance = _Support(null);

    for (var i = 0; i < 3; i++) {
      if (i > 0) {
        // A deliberate break in `LogService`'s consecutive-duplicate fold,
        // and the reason the count below means anything. `_isNewLine` drops a
        // *consecutive* identical body, so three unbroken copies of the
        // rejection line would reach the sink as one and `hasLength(1)` would
        // pass with the `_reported` bound deleted - CLAUDE.md's named trap,
        // and the shape four tests in this repository have already shipped.
        //
        // This used to be done for the case by accident: the support-folder
        // line was unbounded and interleaved between each pair. Bounding that
        // line, which it needed for the same ADR 0013 reason, closed the
        // accident and left the trap - so the break is now explicit.
        LogService.warn('[Paths] (attempt $i)');
      }
      await expectLater(resolveDocumentsRoot(), throwsA(isA<Object>()));
    }

    expect(
      keptAbout('(attempt'),
      hasLength(2),
      reason: 'the fold-breakers themselves ran, or the count below is a fold',
    );
    expect(
      keptAbout('cannot hold the app folder'),
      hasLength(1),
      reason:
          'three failed resolutions, one line - a mutation that drops the '
          '_reported set turns this into three',
    );
    expect(
      keptAbout('no application support folder either'),
      hasLength(1),
      reason:
          'and the same bound covers the support read, which _candidates '
          're-enters on every one of those resolutions',
    );
  });

  test('falls back to the support folder, and says so at warning', () async {
    final support = usable('Support');
    PathProviderPlatform.instance = _Support(support.path);
    debugUseDocumentsCandidates([blocked('Documents')]);

    final root = await resolveDocumentsRoot();

    expect(root.kind, DocumentsRootKind.fallback);
    expect(root.directory.path, appFolderIn(support));
    expect(await root.directory.exists(), isTrue);
    expect(
      root.isUnexpected,
      isTrue,
      reason: 'this is the one kind the user has to be told about',
    );

    final said = keptAbout('[Paths] keeping files in');
    expect(said, hasLength(1));
    expect(said.first, contains(support.path));
    expect(
      keptLevelOf(said.first),
      KeptLevel.warning,
      reason:
          'the app works, but the files are not where every other sentence in '
          'it says they are - that is worth being told rather than merely '
          'being searchable',
    );
  });

  test(
    'remembers the fallback, so Documents coming back does not split the files',
    () async {
      final support = usable('Support');
      PathProviderPlatform.instance = _Support(support.path);
      debugUseDocumentsCandidates([blocked('Documents')]);

      expect((await resolveDocumentsRoot()).kind, DocumentsRootKind.fallback);

      // The next launch, with Documents working again: OneDrive signed back in,
      // or the drive reconnected.
      debugForgetDocumentsRoot();
      clearKeptLines();
      final documents = usable('DocumentsBack');
      debugUseDocumentsCandidates([documents]);

      final root = await resolveDocumentsRoot();

      expect(
        root.kind,
        DocumentsRootKind.fallback,
        reason:
            'the keys and dumps are in the fallback; preferring Documents here '
            'would leave the user with half their files in each',
      );
      expect(root.directory.path, appFolderIn(support));
      expect(
        keptAbout('[Paths] keeping files in'),
        isEmpty,
        reason:
            'and this launch says nothing. `warn` alerts, and continuing in '
            'the fallback is a steady state rather than a failed operation - '
            'one alert per launch for the life of an install is the kind '
            'nobody can act on. It would also be asserting that no Documents '
            'folder on the machine would hold one, on a walk that never '
            'reached Documents at all',
      );
    },
  );

  test('a folder the user picked wins, and is nothing to report', () async {
    final support = usable('Support');
    PathProviderPlatform.instance = _Support(support.path);
    debugUseDocumentsCandidates([blocked('Documents')]);

    // Arrive in the fallback first, so the choice has to beat a remembered
    // one and not just a broken Documents.
    expect((await resolveDocumentsRoot()).kind, DocumentsRootKind.fallback);

    final chosen = usable('Chosen');
    await chooseDocumentsRoot(chosen);

    final root = await resolveDocumentsRoot();

    expect(root.kind, DocumentsRootKind.chosen);
    expect(root.directory.path, appFolderIn(chosen));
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
    PathProviderPlatform.instance = _Support(null);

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
    PathProviderPlatform.instance = _Support(null);
    await expectLater(resolveDocumentsRoot(), throwsA(isA<Object>()));

    final good = usable('Later');
    debugUseDocumentsCandidates([good]);

    expect((await resolveDocumentsRoot()).directory.path, appFolderIn(good));
  });

  test('a choice forgets the fallback, so Documents is tried again', () async {
    // The survivor of a mutation run, and the fix for a review finding that
    // nothing else holds. Left set, `usedFallback` keeps the support folder
    // ahead of Documents for ever - so a chosen folder that later fails skips
    // Documents entirely, lands back on the fallback, and the notice then
    // reads "qUnleashed could not use the Documents folder" about a Documents
    // folder that is working. The user goes and diagnoses the wrong thing.
    //
    // The sibling case below does not catch this: it never arrives in the
    // fallback, so the flag is false either way and the chain reaches
    // Documents whether or not the choice forgets it. Arriving there first is
    // the whole arrangement.
    final support = usable('Support');
    PathProviderPlatform.instance = _Support(support.path);
    debugUseDocumentsCandidates([blocked('Documents')]);
    expect((await resolveDocumentsRoot()).kind, DocumentsRootKind.fallback);

    // A folder the picker accepted and the filesystem will not: a read-only
    // drive, an ACL, a share that dropped in between. And Documents working
    // again by the time it is tried.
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
    expect(
      root.isUnexpected,
      isFalse,
      reason: 'and so nothing is drawn, rather than blaming Documents',
    );
  });

  test('a folder the user picked losing is reported at warning', () async {
    // Every other candidate losing is how the chain is meant to work, and is
    // `caught`. This one is the user asking for something that did not
    // happen, with the app about to write somewhere else.
    final support = usable('Support');
    PathProviderPlatform.instance = _Support(support.path);
    debugUseDocumentsCandidates([usable('Documents')]);
    await chooseDocumentsRoot(blocked('Picked'));

    final root = await resolveDocumentsRoot();

    expect(
      root.kind,
      DocumentsRootKind.documents,
      reason:
          'the choice is forgotten as a *fallback* preference but not as a '
          'choice, so the chain carries on past it rather than stopping',
    );
    final said = keptAbout('cannot hold the app folder');
    expect(said, hasLength(1));
    expect(said.first, contains('chosen folder'));
    expect(keptLevelOf(said.first), KeptLevel.warning);
  });

  test('an empty support path is not treated as a folder', () async {
    // `io.Directory('')` reaches `pathJoin` as a relative path, so the app
    // would create `qUnleashed` beside its own executable and write the
    // user's keys there. `_windowsDocumentsDirectory` guards its own answer
    // for this; the support folder is the other way in.
    debugUseDocumentsCandidates([blocked('Documents')]);
    PathProviderPlatform.instance = _Support('');

    await expectLater(resolveDocumentsRoot(), throwsA(isA<Object>()));

    expect(
      io.Directory(kAppDocumentsFolderName).existsSync(),
      isFalse,
      reason: 'relative to the process working directory, which is the repo',
    );
  });

  test('a stored choice of the wrong type does not stop the app', () async {
    // `shared_preferences` reads are per-key casts over an already-open
    // store, so one wrong-typed value throws from `getString` while every
    // other key reads fine. The store's contract is that it never throws: a
    // resolution that rejected here would take out every storage feature in
    // the app over a single bad preference.
    SharedPreferences.setMockInitialValues({'storage.documents.root': 7});
    final documents = usable('Documents');
    debugUseDocumentsCandidates([documents]);

    final root = await resolveDocumentsRoot();

    expect(root.directory.path, appFolderIn(documents));
    expect(
      keptAbout('could not read the chosen folder'),
      hasLength(1),
      reason:
          'the user picked a folder and the app is resolving somewhere else, '
          'which nothing else would say',
    );
  });

  test('an unreadable choice is said once, not once per resolution', () async {
    // The read is deliberately not cached on failure, so that a store which
    // opens later still honours the choice - which means `_candidates` calls
    // it again on every re-resolution, and resolution re-runs per file
    // operation while it keeps failing. ADR 0013 section 5, in the store this
    // time rather than in the chain.
    SharedPreferences.setMockInitialValues({'storage.documents.root': 7});
    debugUseDocumentsCandidates([blocked('Documents')]);
    PathProviderPlatform.instance = _Support(null);

    for (var i = 0; i < 3; i++) {
      // The same deliberate fold break as the case above, for the same
      // reason. Note the store is *not* reset between attempts: its say-once
      // flag is per process, and `debugForgetDocumentsRoot` clearing it is
      // what makes each test a fresh one.
      if (i > 0) LogService.warn('[Paths] (try $i)');
      await expectLater(resolveDocumentsRoot(), throwsA(isA<Object>()));
    }

    expect(keptAbout('(try'), hasLength(2));
    expect(keptAbout('could not read the chosen folder'), hasLength(1));
  });

  test(
    'a fallback flag of the wrong type is reported, not swallowed',
    () async {
      // The case that reversed a decision. This read used to be silent, on the
      // grounds that a broken store fails `chosen()` first and that line
      // carries the consequence - true for a store that will not open, false
      // for the per-key cast above. Silent, the consequence was: Documents goes
      // first, wins, `isUnexpected` is false, the notice vanishes, and the
      // user's files stay in the fallback. The data split the candidate
      // ordering exists to prevent, reached without a word anywhere.
      SharedPreferences.setMockInitialValues({
        'storage.documents.fallback_used': 'yes',
      });
      PathProviderPlatform.instance = _Support(usable('Support').path);
      debugUseDocumentsCandidates([usable('Documents')]);

      await resolveDocumentsRoot();

      expect(
        keptAbout('could not read whether the app is set up outside Documents'),
        hasLength(1),
      );
    },
  );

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
      root.kind,
      DocumentsRootKind.documents,
      reason:
          'nothing else asserts the override branch\'s kind, and if it ever '
          'answered fallback then all ten files that install a scratch root '
          'would start drawing the storage notice on every screen they mount',
    );
  });

  test('re-reads the storage permission on every call, not once per process', () async {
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
