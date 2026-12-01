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
// answers `PathExistsException`, errno 183, which is what these cases produce;
// and only an entry that exists and cannot be entered - a dangling junction, a
// OneDrive placeholder whose sync root is gone - answers the
// `PathNotFoundException`, errno 2, that QUNLEASHED-5 reports. That last state
// cannot be built portably from a test, and the chain does not read the errno,
// so what is covered is the branch and not the cause.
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
      await expectLater(resolveDocumentsRoot(), throwsA(isA<Object>()));
    }

    expect(
      keptAbout('cannot hold the app folder'),
      hasLength(1),
      reason:
          'three failed resolutions, one line - a mutation that drops the '
          '_reported set turns this into three',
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
