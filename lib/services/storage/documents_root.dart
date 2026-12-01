import 'dart:io' as io;

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../logging.dart';
import '../settings/persist.dart';
import '../../components/path.dart';
import 'permissions.dart';

const String kAppDocumentsFolderName = 'qUnleashed';

/// Which candidate answered, which is the only thing a surface needs from
/// [DocumentsRoot].
///
/// Not a severity and not a message. The notice decides what to say; this says
/// what happened.
enum DocumentsRootKind {
  /// A folder the user picked. Nothing to report: it is what they asked for.
  chosen,

  /// The user-visible Documents folder — the place this app is designed around,
  /// because people back up their own key dumps with a file manager.
  documents,

  /// The application support folder, used because nothing above it would hold
  /// a directory. The app works and the files are reachable, but they are not
  /// where the user or this app's own documentation says they are, so a
  /// surface that can say so should.
  fallback,
}

/// The folder the app writes into, and whether it is the one it wanted.
///
/// A record of a *proven* folder: [resolveDocumentsRoot] only returns one it
/// has created, which is the difference from every earlier version of this
/// code. `userDocumentsDirectory` named a path and the caller found out
/// whether it existed by failing — `PathNotFoundException: Creation failed ...
/// errno = 2` out of whatever the user had just tapped (QUNLEASHED-5, #514).
class DocumentsRoot {
  const DocumentsRoot(this.directory, this.kind);

  /// The app's own folder, created and ready to write into.
  final io.Directory directory;

  final DocumentsRootKind kind;

  /// Whether the user should be told where their files went.
  ///
  /// [DocumentsRootKind.chosen] is deliberately not worth telling: a folder
  /// the user picked is not news to them.
  bool get isUnexpected => kind == DocumentsRootKind.fallback;
}

/// Stands in for the user's Documents folder while a test runs.
///
/// Every candidate below hangs off the platform's own idea of Documents. On
/// macOS and Linux that reads `HOME` directly rather than going through
/// `path_provider` - so a test that stubs the platform interface still writes
/// into the real one. Windows asks the platform interface first and falls back
/// to the environment, so a stub does reach it there; either way this is what
/// a test should set, and nothing else.
io.Directory? _debugDocumentsRoot;

/// Points every app path at [dir], or back at the user's own folder for null.
///
/// For tests. Without it a case that touches storage writes into the
/// developer's actual `Documents/qUnleashed`, alongside their devices, and
/// leaves it there.
///
/// It also short-circuits [resolveDocumentsRoot]'s memo, so a case may set it
/// in `setUp` after an earlier case has already resolved a real one.
@visibleForTesting
void debugUseDocumentsRoot(io.Directory? dir) => _debugDocumentsRoot = dir;

List<io.Directory>? _debugCandidates;

/// Stands in for *this platform's* Documents candidates, which is a different
/// seam from [debugUseDocumentsRoot].
///
/// [debugUseDocumentsRoot] short-circuits [resolveDocumentsRoot] entirely,
/// which is what the ten files that only want a scratch folder need — and
/// which means it cannot reach the chain at all. The chain is the whole of
/// #514: that a candidate which cannot hold a directory is rejected and the
/// next one tried, in the order [_candidates] builds.
///
/// A seam and not a real broken folder because the interesting candidate is
/// `SHGetKnownFolderPath`'s answer, and no test can make Windows fail on a
/// Linux runner. What the tests *do* make real is the failure: the directory
/// handed in here is one whose parent is a file, so `create(recursive: true)`
/// fails for the same reason it does on the three installs in QUNLEASHED-5 —
/// a parent the OS will not let a child be created under.
@visibleForTesting
void debugUseDocumentsCandidates(List<io.Directory>? candidates) =>
    _debugCandidates = candidates;

/// Where this platform keeps the user's documents, best candidate first.
///
/// A list and not an answer, which is the shape QUNLEASHED-5 asked for. #435
/// made Windows *ask* instead of assuming `%USERPROFILE%\Documents`, and that
/// was right as far as it went: `SHGetKnownFolderPath` is the only answer that
/// follows OneDrive's Known Folder Move or a folder relocated by hand. What it
/// could not do is recover, because it returned one path and the caller had to
/// live with it.
///
/// Both of the Windows entries can be the broken one:
///
///  * the known folder can fail. `KF_FLAG_DEFAULT` **verifies** the folder is
///    present - *"If this flag isn't set, then an attempt is made to verify
///    that the folder is truly present at the path"*, and on failure the call
///    *"returns a failure code, and no path is returned"*. Only `E_INVALIDARG`
///    and `E_FAIL` are rethrown by `path_provider_windows`; the rest become a
///    null, which `path_provider` turns into `MissingPlatformDirectoryException`.
///  * the environment guess can be a directory entry Windows accepts and
///    cannot enter - a dangling junction, or a OneDrive placeholder whose sync
///    root is gone. Probed against Dart 3.13.1: a `Documents` that is merely
///    absent is created by `create(recursive: true)` and never reaches this
///    code at all, a file in its place answers errno 183, and only the
///    unenterable entry answers the errno 2 the issue reports.
///
/// Which of the two failed on the three installs in QUNLEASHED-5 was not
/// recordable before this, because nothing said which branch produced the
/// path. [resolveDocumentsRoot] now names every candidate it rejects.
Future<List<io.Directory>> userDocumentsCandidates() async {
  final override = _debugCandidates;
  if (override != null) return override;

  final sep = io.Platform.pathSeparator;

  if (io.Platform.isWindows) {
    final candidates = <io.Directory>[];
    final known = await _windowsDocumentsDirectory();
    if (known != null) candidates.add(known);
    final userProfile = io.Platform.environment['USERPROFILE'];
    if (userProfile != null && userProfile.isNotEmpty) {
      candidates.add(io.Directory('$userProfile${sep}Documents'));
    }
    return candidates;
  }

  if (io.Platform.isMacOS) {
    final home = _macosRealHomeDirectory();
    if (home != null && home.isNotEmpty) {
      return [io.Directory('$home${sep}Documents')];
    }
    return const [];
  }

  if (io.Platform.isLinux) {
    final home = io.Platform.environment['HOME'];
    if (home != null && home.isNotEmpty) {
      return [io.Directory('$home${sep}Documents')];
    }
    return const [];
  }

  if (io.Platform.isAndroid) {
    final documents = await _androidPublicDocumentsDirectory();
    if (documents != null) return [documents];
    return const [];
  }

  // iOS: getApplicationDocumentsDirectory() returns the app sandbox
  // Documents folder, which is the correct (and only writable) location.
  return [await getApplicationDocumentsDirectory()];
}

/// The user's Documents folder, as a path rather than as a proven directory.
///
/// Kept for the two callers that want the *place* and not the app's folder in
/// it: the archive's legacy-folder migration, which looks for the lowercase
/// `qunleashed` this app used to write, and `test/windows_documents_path_test`.
/// Anything that is going to write a file wants [appDocumentsDirectory],
/// which proves the folder before handing it over.
Future<io.Directory> userDocumentsDirectory() async {
  final override = _debugDocumentsRoot;
  if (override != null) return override;
  final candidates = await userDocumentsCandidates();
  if (candidates.isNotEmpty) return candidates.first;
  return getApplicationDocumentsDirectory();
}

/// Where Windows says Documents is, or null if it will not say.
///
/// `getApplicationDocumentsPath` on Windows is
/// `getPath(WindowsKnownFolder.Documents)` - `SHGetKnownFolderPath` for
/// `FOLDERID_Documents`. Checked in `path_provider_windows` rather than
/// assumed: on macOS the same call would return the *sandbox* container's
/// Documents, which is why that platform reads `HOME` above and why this is
/// Windows-only.
///
/// Null rather than a throw for every way it can fail, because the caller has
/// further candidates and a startup path that must not break on a platform
/// channel: `path_provider_windows` is pure Dart over FFI, but the interface
/// can still be stubbed, missing or throw.
Future<io.Directory?> _windowsDocumentsDirectory() async {
  try {
    final documents = await getApplicationDocumentsDirectory();
    if (documents.path.isNotEmpty) return documents;
  } catch (e) {
    // `caught`: there is another candidate behind this one and the user sees
    // nothing, but a machine where Windows will not name its own known folder
    // is the first thing to look at when the rest of the chain fails too.
    LogService.caught('[Paths] Windows would not name Documents: $e');
  }
  return null;
}

/// [_windowsDocumentsDirectory] under test.
///
/// Its call site is Windows-only and CI runs the suite on ubuntu, so the two
/// branches are reached here rather than through [userDocumentsCandidates].
/// `Scrub.debugHomePatternCount` is the same arrangement for the same reason.
@visibleForTesting
Future<io.Directory?> debugWindowsDocumentsDirectory() =>
    _windowsDocumentsDirectory();

/// Resolves the shared, user-visible Documents directory on Android
/// (e.g. /storage/emulated/0/Documents) instead of the app-private
/// container that [getApplicationDocumentsDirectory] returns there.
Future<io.Directory?> _androidPublicDocumentsDirectory() async {
  final sep = io.Platform.pathSeparator;

  // getExternalStorageDirectory() -> /storage/emulated/0/Android/data/<pkg>/files
  // The external storage root is everything before the "/Android/" segment.
  final external = await getExternalStorageDirectory();
  if (external != null) {
    final marker = '${sep}Android$sep';
    final index = external.path.indexOf(marker);
    if (index > 0) {
      final root = external.path.substring(0, index);
      return io.Directory('$root${sep}Documents');
    }
  }

  // Fallback to the conventional primary external storage path.
  return io.Directory('${sep}storage${sep}emulated${sep}0${sep}Documents');
}

/// The user's own home folder on a desktop, or null.
///
/// On macOS the real one, not the sandbox container's, for the reason
/// [userDocumentsCandidates] gives. Null on Android and iOS, which have no
/// home folder a user would recognise.
String? desktopHomeDirectory() {
  if (io.Platform.isMacOS) return _macosRealHomeDirectory();
  final String? home;
  if (io.Platform.isWindows) {
    home = io.Platform.environment['USERPROFILE'];
  } else if (io.Platform.isLinux) {
    home = io.Platform.environment['HOME'];
  } else {
    return null;
  }
  return home == null || home.isEmpty ? null : home;
}

String? _macosRealHomeDirectory() {
  final home = io.Platform.environment['HOME'];
  if (home == null || home.isEmpty) return null;
  final sandboxMarker =
      '${io.Platform.pathSeparator}Library'
      '${io.Platform.pathSeparator}Containers'
      '${io.Platform.pathSeparator}';
  final markerIndex = home.indexOf(sandboxMarker);
  if (markerIndex > 0) {
    return home.substring(0, markerIndex);
  }
  return home;
}

/// Whether this platform may write somewhere other than Documents.
///
/// Desktop only, and the line is the whole reason this is a getter rather than
/// a constant in the candidate list. On Android a folder that will not open is
/// a **permission**, not a broken filesystem: `MANAGE_EXTERNAL_STORAGE` is
/// revocable, three surfaces draw a notice about it, and the user can grant it
/// from system settings. A fallback there would answer that denial by quietly
/// moving the user's keys into the sandbox, where the file manager they back
/// up with cannot see them - and then the grant would arrive and the app would
/// still be in the wrong place. So Android and iOS keep the old behaviour
/// exactly: the create throws, and the surface that was waiting says why.
bool get _mayFallBack =>
    io.Platform.isWindows || io.Platform.isMacOS || io.Platform.isLinux;

typedef _Candidate = ({io.Directory parent, DocumentsRootKind kind});

/// Everywhere the app's folder could go, best first.
Future<List<_Candidate>> _candidates() async {
  final out = <_Candidate>[];
  final seen = <String>{};

  void add(io.Directory parent, DocumentsRootKind kind) {
    if (parent.path.isEmpty) return;
    // An empty-string path reaches `pathJoin` as a relative one and would put
    // the user's keys beside the executable. Deduplicated because the two
    // Windows candidates are the same folder on a machine whose Documents was
    // never redirected, and a duplicate would be rejected twice and reported
    // twice.
    if (!seen.add(parent.path)) return;
    out.add((parent: parent, kind: kind));
  }

  final chosen = await documentsRootStore.chosen();
  if (chosen != null) add(io.Directory(chosen), DocumentsRootKind.chosen);

  final support = _mayFallBack ? await _applicationSupportDirectory() : null;

  // Before Documents, deliberately. Once this install has written files into
  // the fallback, Documents coming back - OneDrive signing in again, a drive
  // reconnecting - must not silently move the app to a folder where the user's
  // keys and dumps are not. Data continuity beats the ideal location, and the
  // notice plus the folder picker is how the user gets out of it.
  if (support != null && await documentsRootStore.usedFallback()) {
    add(support, DocumentsRootKind.fallback);
  }

  for (final documents in await userDocumentsCandidates()) {
    add(documents, DocumentsRootKind.documents);
  }

  if (support != null) add(support, DocumentsRootKind.fallback);

  return out;
}

Future<io.Directory?> _applicationSupportDirectory() async {
  try {
    return await getApplicationSupportDirectory();
  } catch (e) {
    // The last candidate in the chain. Nothing below it, so the chain ends by
    // rethrowing whatever Documents failed with - which is the error the user
    // would have seen anyway, and the better one to report.
    LogService.caught('[Paths] no application support folder either: $e');
    return null;
  }
}

Future<io.Directory> _appFolderIn(io.Directory parent) async {
  final dir = io.Directory(pathJoin([parent.path, kAppDocumentsFolderName]));
  await dir.create(recursive: true);
  return dir;
}

Future<DocumentsRoot>? _resolved;

/// Candidate paths already reported as unusable, so one is said once.
///
/// `appDocumentsDirectory` runs on every file operation and [_resolved] holds
/// a *success* only, so without this a machine where the first candidate
/// always fails - a standing Android denial is the live case - would log a
/// line per file operation. That is ADR 0013 §5's failure exactly: one looping
/// site became 94 % of a release's volume and the burst client-discarded two
/// of every three real errors.
final Set<String> _reported = {};

/// The app's folder, created, with the reason it is where it is.
///
/// Memoised on success and **not** on failure. A rejected resolution is not a
/// permanent fact: on Android it is a permission the user can still grant from
/// system settings, and on desktop a disconnected drive can come back. Cached,
/// the first launch's failure would outlive its cause for the life of the
/// process.
Future<DocumentsRoot> resolveDocumentsRoot() async {
  // Ahead of the memo, so a test may set the override in `setUp` after an
  // earlier case has resolved a real folder.
  final override = _debugDocumentsRoot;
  if (override != null) {
    return DocumentsRoot(
      await _appFolderIn(override),
      DocumentsRootKind.documents,
    );
  }

  final cached = _resolved;
  if (cached != null) return cached;
  final run = _resolveOnce();
  _resolved = run;
  try {
    return await run;
  } catch (_) {
    _resolved = null;
    rethrow;
  }
}

Future<DocumentsRoot> _resolveOnce() async {
  Object? lastError;
  StackTrace? lastStack;

  for (final candidate in await _candidates()) {
    try {
      final dir = await _appFolderIn(candidate.parent);
      if (candidate.kind == DocumentsRootKind.fallback) {
        // `warn` and not `caught`: the app works, but it is keeping the user's
        // keys and dumps somewhere other than where this app's own screens and
        // translations say they are, and that is worth being told about rather
        // than merely searchable.
        LogService.warn(
          '[Paths] keeping files in "${dir.path}": no Documents folder on '
          'this machine would hold one',
        );
        await documentsRootStore.markFallbackUsed();
      }
      return DocumentsRoot(dir, candidate.kind);
    } catch (e, st) {
      lastError = e;
      lastStack = st;
      if (_reported.add(candidate.parent.path)) {
        LogService.caught(
          '[Paths] "${candidate.parent.path}" cannot hold the app folder: '
          '${LogService.describe(e, st)}',
        );
      }
    }
  }

  // Nowhere worked, or there was nowhere to try. The throw is the contract
  // every caller already handles, and it carries the real error rather than
  // one invented here: the folder is still the right answer to "where does
  // this go", the OS is what refuses, and the refusal arrives at the operation
  // the user started.
  if (lastError != null) {
    Error.throwWithStackTrace(lastError, lastStack ?? StackTrace.current);
  }
  throw io.FileSystemException(
    'no candidate directory for $kAppDocumentsFolderName',
  );
}

/// The app's folder under the user's Documents directory, created if missing.
///
/// Still returns the directory when the storage permission was refused, and
/// still throws if creating it then fails. That is deliberate and it is the
/// shape every caller already handles: the OS is what refuses, and the refusal
/// arrives at the operation the user actually started rather than here.
///
/// What changed in #351 is that the refusal is now *also* written down.
/// `ensureAndroidStoragePermission` reports it to `PermissionCenter`, so the
/// surfaces that hang off this path can say why they are empty — the IR
/// library dialog, Archive and Settings → Storage. Before, this bare `await`
/// was the single place a denied `MANAGE_EXTERNAL_STORAGE` went to die, for
/// every storage path in the app.
///
/// The bool is deliberately not branched on here. Refusing to return a path
/// would turn one denial into a throw out of every caller, including the
/// startup recovery pass that #350 had to stop reporting as a failed ambient
/// service.
///
/// What changed in #514 is that the folder is *proven* rather than named, and
/// that there is a candidate behind the first one — see [resolveDocumentsRoot]
/// and [_mayFallBack]. The permission call stays out here, outside the memo,
/// because #351's contract is that the status is re-read on every call so a
/// grant made later is seen at once.
Future<io.Directory> appDocumentsDirectory() async {
  // Called, not read. The answer reaches `PermissionCenter` through the sink
  // the composition root installed; the bool is dropped here deliberately,
  // and the paragraph above is why.
  await ensureAndroidStoragePermission();
  return (await resolveDocumentsRoot()).directory;
}

/// Records the folder the user picked, and resolves into it from now on.
///
/// The one route out of [DocumentsRootKind.fallback], and the only reason a
/// user whose Documents folder is broken is not stuck with the notice for the
/// life of the install.
///
/// [parent] is the folder the user chose; the app's own folder is created
/// inside it, so what they see afterwards is a `qUnleashed` folder where they
/// put it rather than their choice being quietly renamed.
///
/// **Files already written to a fallback are not moved.** Deliberately out of
/// scope for #514: a move is a recursive copy with its own failure modes and
/// its own surface, and the alternative to doing it badly is saying so.
Future<void> chooseDocumentsRoot(io.Directory parent) async {
  await documentsRootStore.choose(parent.path);
  _resolved = null;
  _reported.clear();
}

/// Clears this file's process-wide state.
///
/// The resolved root, the say-once set and the store's cache are library
/// statics with no owner, which is the shape CLAUDE.md devotes an anti-pattern
/// to. `test/flutter_test_config.dart` calls this for the same reason it
/// resets `LogService`'s line fold.
///
/// [debugUseDocumentsRoot]'s override is **not** cleared here, and that is the
/// difference between this and the other five resets. Eight test files install
/// one in `setUpAll` and take it down in `tearDownAll`, so a per-test reset
/// would pull the folder out from under every case but the first. The override
/// short-circuits ahead of the memo anyway, so it needs no clearing to stay
/// honest.
@visibleForTesting
void debugForgetDocumentsRoot() {
  _resolved = null;
  _reported.clear();
  documentsRootStore.debugReset();
}

/// Remembers which folder the app writes into, across launches.
///
/// Two facts and not one path. The folder the user picked is a choice and is
/// worth nothing to report; a fallback that was used is not a choice but still
/// has to outlive the process, or the next launch would prefer Documents again
/// and split the user's files across two folders.
///
/// The fallback is a bool rather than its path because there is exactly one
/// fallback and it is wherever `getApplicationSupportDirectory` says, which is
/// derived rather than remembered. Storing the path would let the two disagree.
///
/// Never throws. A store that will not open answers "no choice, no fallback",
/// which resolves the way a fresh install does rather than refusing to start.
class DocumentsRootStore {
  DocumentsRootStore();

  static const String _chosenKey = 'storage.documents.root';
  static const String _fallbackKey = 'storage.documents.fallback_used';

  String? _chosen;
  bool _readChosen = false;
  bool? _usedFallback;

  /// The folder the user picked, or null.
  Future<String?> chosen() async {
    if (_readChosen) return _chosen;
    try {
      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getString(_chosenKey);
      _readChosen = true;
      return _chosen = (stored == null || stored.isEmpty) ? null : stored;
    } catch (e, st) {
      // Not cached, so a store that opens later still honours the choice.
      // `caught`: the user picked a folder and the app is about to resolve
      // somewhere else, which nothing else would say.
      LogService.caught(
        '[Paths] could not read the chosen folder, so resolving without it: '
        '${LogService.describe(e, st)}',
      );
      return null;
    }
  }

  Future<void> choose(String path) async {
    _chosen = path;
    _readChosen = true;
    await persistSetting(
      'the folder qUnleashed keeps its files in',
      (prefs) => prefs.setString(_chosenKey, path),
    );
  }

  /// Whether this install has already resolved into the fallback.
  Future<bool> usedFallback() async {
    final cached = _usedFallback;
    if (cached != null) return cached;
    try {
      final prefs = await SharedPreferences.getInstance();
      return _usedFallback = prefs.getBool(_fallbackKey) ?? false;
    } catch (_) {
      // Deliberately silent, and the only read in this file that is. A store
      // that will not open fails [chosen] too, one call earlier in
      // [_candidates], and that one already says so with its consequence -
      // so a line here is a second report of one fault. The cost of answering
      // false is that Documents is tried first on a machine where it already
      // failed once, which is one failed `create` and self-correcting.
      //
      // Not cached, so a store that opens later is still read.
      return false;
    }
  }

  /// Records that the fallback is in use. Idempotent.
  Future<void> markFallbackUsed() async {
    if (_usedFallback == true) return;
    _usedFallback = true;
    await persistSetting(
      'that qUnleashed is keeping its files outside Documents',
      (prefs) => prefs.setBool(_fallbackKey, true),
    );
  }

  /// Drops the caches, for a test. The stored values are left alone —
  /// `SharedPreferences.setMockInitialValues` is what controls those.
  void debugReset() {
    _chosen = null;
    _readChosen = false;
    _usedFallback = null;
  }
}

/// The one instance, which this file reaches through.
///
/// A library-level final rather than a parameter threaded through every path
/// helper, for the reason `storageAskedStore` gives: these functions are
/// reached from the home-screen widget's isolate and from dozens of unit
/// tests, and none of them has a composition root to be handed one by.
final DocumentsRootStore documentsRootStore = DocumentsRootStore();
