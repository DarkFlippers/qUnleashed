import 'dart:io' as io;

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../logging.dart';
import '../prefs_reader.dart';
import '../settings/persist.dart';
import '../../components/path.dart';
import 'permissions.dart';

const String kAppDocumentsFolderName = 'qUnleashed';

/// Which candidate answered.
///
/// Not a severity and not a message. The notice decides what to say; this and
/// [DocumentsRoot]'s two flags say what happened.
enum DocumentsRootKind {
  /// A folder the user picked. Nothing to report: it is what they asked for.
  chosen,

  /// The user-visible Documents folder — the place this app is designed around,
  /// because people back up their own key dumps with a file manager.
  documents,

  /// The application support folder, reached because nothing ahead of it in
  /// [_candidates] would hold a directory.
  ///
  /// Whether Documents was among those tried is [DocumentsRoot.remembered],
  /// not something to infer from here: on an install that already resolved
  /// into the fallback once, the fallback is offered *first* and Documents is
  /// never reached.
  fallback,
}

/// The folder the app writes into, and how it compares to the one it wanted.
///
/// A record of a *proven* folder: [resolveDocumentsRoot] only returns one it
/// has created, which is the difference from every earlier version of this
/// code. `userDocumentsDirectory` named a path and the caller found out
/// whether it existed by failing — `PathNotFoundException: Creation failed ...
/// errno = 2` out of whatever the user had just tapped (QUNLEASHED-5, #514).
///
/// **Proven once, not proven continuously.** The resolution is memoised for
/// the life of the process and [directory] is a live filesystem handle, so a
/// folder the user deletes, or a drive they unplug, turns a true
/// [DocumentsRoot] into a false one with nothing re-checking. Every caller in
/// `paths.dart` creates its own subfolder with `create(recursive: true)`,
/// which re-creates the parent, so nothing in the app depends on the
/// guarantee holding after the first resolution.
///
/// The three fields are what every consumer needs and nothing more, and they
/// are **recorded rather than re-derived**. The first version carried only
/// `(directory, kind)`, and three places then compensated for the missing
/// provenance in three different ways: the candidate walk returned a record to
/// plumb one bool out to a log line, the string the user reads was written in
/// the past tense so it would not be false, and the notice rebuilt the app
/// folder's path to string-compare whether the pick had won. It also left a
/// hole none of them closed — see [isUnexpected].
///
/// The constructor is private because all of this is an invariant of
/// [_resolveOnce] and of nothing else. A public one let any importer of
/// `paths.dart` mint a root naming a folder that does not exist, or a support
/// folder tagged [DocumentsRootKind.documents] — the silent direction, where
/// [isUnexpected] goes false and the notice never draws.
class DocumentsRoot {
  DocumentsRoot._(
    this.directory,
    this.kind, {
    required this.choiceLost,
    required this.remembered,
  });

  /// The app's own folder, created and ready to write into.
  final io.Directory directory;

  final DocumentsRootKind kind;

  /// Whether a folder the user had picked was tried and would not hold it.
  ///
  /// True means the app is **not** where the user asked it to be, whatever
  /// [kind] says — including the case where it landed somewhere perfectly
  /// ordinary.
  final bool choiceLost;

  /// Whether this install was already set up outside Documents before the
  /// walk began, which is what decides whether Documents was tried at all.
  final bool remembered;

  /// Whether the user should be told where their files went.
  ///
  /// A `switch` and not `kind == fallback`, so a fourth kind fails to compile
  /// here rather than defaulting to "nothing to say" — the house pattern is
  /// `FlipperConnectErrorKind` consumed by an exhaustive switch, for the same
  /// reason.
  ///
  /// [choiceLost] is the other half, and it closes a hole the first version
  /// had: a user picks a folder, the drive is gone a week later, the chain
  /// falls through to a healthy Documents — so `kind` is
  /// [DocumentsRootKind.documents], nothing is drawn, and their choice has
  /// been dropped with only a log line nobody reads. The app being somewhere
  /// reasonable is not the same as its being where they said.
  bool get isUnexpected =>
      choiceLost ||
      switch (kind) {
        DocumentsRootKind.chosen => false,
        DocumentsRootKind.documents => false,
        DocumentsRootKind.fallback => true,
      };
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
/// Checked ahead of [resolveDocumentsRoot]'s memo. That ordering is no longer
/// what keeps it honest - `debugForgetDocumentsRoot` clears the memo before
/// every test - but it is what lets a case set this *after* resolving once,
/// and `documents_root_test.dart` pins that so the two lines cannot be
/// swapped unnoticed.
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
/// next one tried, in the order [_candidates] builds. Routing those ten files
/// through the chain instead would also make each of them read the preference
/// store, which without `setMockInitialValues` either hangs or lands a line in
/// their log budgets - so the two seams are required rather than indulgent.
///
/// A seam and not a real broken folder because the interesting candidate is
/// `SHGetKnownFolderPath`'s answer, and no test can make Windows fail on a
/// Linux runner. What the tests *do* make real is the failure: the directory
/// handed in here is one whose parent is a file, so `create(recursive: true)`
/// fails against a parent the OS will not let a child be created under.
///
/// Not cleared by [debugForgetDocumentsRoot], like [debugUseDocumentsRoot]: a
/// seam belongs to the case that set it.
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
///  * the known folder can fail. `KF_FLAG_DEFAULT` is no flags, so
///    `KF_FLAG_DONT_VERIFY` is *unset* - and of that flag Microsoft's
///    `KNOWN_FOLDER_FLAG` page says *"If this flag isn't set, then an attempt
///    is made to verify that the folder is truly present at the path"*, and
///    that on failure the call *"returns a failure code, and no path is
///    returned"*. Only `E_INVALIDARG` and `E_FAIL` are rethrown by
///    `path_provider_windows`; the rest become a null, which `path_provider`
///    turns into `MissingPlatformDirectoryException`.
///  * the environment guess can be a directory entry Windows accepts and
///    cannot enter - a dangling junction, or a OneDrive placeholder whose sync
///    root is gone. Probed against Dart 3.13.1: a `Documents` that is merely
///    absent is created by `create(recursive: true)` and never reaches this
///    code at all, a file in its place answers `PathExistsException`, and only
///    the unenterable entry answers the `PathNotFoundException` the issue
///    reports.
///
/// Which of the two failed on the three installs in QUNLEASHED-5 was not
/// recordable before this, because nothing said which branch produced the
/// path. [resolveDocumentsRoot] now names every candidate it rejects.
Future<List<io.Directory>> _userDocumentsCandidates() async {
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
  final candidates = await _userDocumentsCandidates();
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
/// branches are reached here rather than through the candidate list.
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
/// On macOS the real one, not the sandbox container's, for the reason the
/// candidate list gives. Null on Android and iOS, which have no home folder a
/// user would recognise.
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
/// revocable, every storage surface draws a notice about it, and the user can
/// grant it from system settings. A fallback there would answer that denial by
/// quietly moving the user's keys into the sandbox, where the file manager
/// they back up with cannot see them - and then the grant would arrive and the
/// app would still be in the wrong place. So Android and iOS keep the old
/// behaviour exactly: the create throws, and the surface that was waiting says
/// why.
bool get _mayFallBack =>
    io.Platform.isWindows || io.Platform.isMacOS || io.Platform.isLinux;

typedef _Candidate = ({io.Directory parent, DocumentsRootKind kind});

/// Everywhere the app's folder could go, best first.
Future<List<_Candidate>> _candidates() async {
  final out = <_Candidate>[];
  final seen = <String>{};

  void add(io.Directory parent, DocumentsRootKind kind) {
    // An empty-string path reaches `pathJoin` as a relative one and would put
    // the user's keys beside the executable. The candidate sources with no
    // check of their own are the iOS branch above and the support folder.
    if (parent.path.isEmpty) return;
    // Deduplicated because the two Windows candidates are the same folder on a
    // machine whose Documents was never redirected, which would cost a second
    // pointless `create`. It does **not** save a second log line - `_reported`
    // already bounds that.
    //
    // The first tag for a path wins, which is what makes a user picking their
    // own Documents folder come out `chosen` (silent) rather than `documents`,
    // and one picking the support folder come out `chosen` rather than
    // `fallback` (so no notice). Both are wanted; neither is stated anywhere
    // but here.
    if (!seen.add(_dedupKey(parent))) return;
    out.add((parent: parent, kind: kind));
  }

  await _documentsRootStore.load();

  final chosen = _documentsRootStore.chosen;
  if (chosen != null) add(io.Directory(chosen), DocumentsRootKind.chosen);

  final support = _mayFallBack ? await _applicationSupportDirectory() : null;

  // Before Documents, deliberately. Once this install has written files into
  // the fallback, Documents coming back - OneDrive signing in again, a drive
  // reconnecting - must not silently move the app to a folder where the user's
  // keys and dumps are not. Data continuity beats the ideal location, and the
  // notice plus the folder picker is how the user gets out of it.
  if (support != null && _documentsRootStore.usedFallback) {
    add(support, DocumentsRootKind.fallback);
  }

  for (final documents in await _userDocumentsCandidates()) {
    add(documents, DocumentsRootKind.documents);
  }

  if (support != null) add(support, DocumentsRootKind.fallback);

  return out;
}

/// What two candidates have to share to count as one folder.
///
/// Case-folded on Windows, where `C:\Users\x\Documents` and
/// `C:\Users\X\Documents` are the same directory and the known folder and the
/// environment guess can disagree on the spelling of the profile name.
String _dedupKey(io.Directory parent) =>
    io.Platform.isWindows ? parent.path.toLowerCase() : parent.path;

Future<io.Directory?> _applicationSupportDirectory() async {
  try {
    return await getApplicationSupportDirectory();
  } catch (e) {
    // Normally the last candidate, and then the chain ends by rethrowing
    // whatever Documents failed with - the error the user would have seen
    // anyway, and the better one to report. On an install already set up
    // outside Documents it is the *first* candidate, and losing it means the
    // app no longer knows where the user's existing files are.
    //
    // Bounded, because `_candidates` is re-entered on every re-resolution and
    // `resolveDocumentsRoot` deliberately does not memoise a failure - so
    // unbounded this is one line per file operation on the machine where it
    // keeps failing. ADR 0013 §5.
    if (_saidOnce('support|${e.runtimeType}')) {
      LogService.caught('[Paths] no application support folder either: $e');
    }
    return null;
  }
}

/// Every folder the app's own files could be in - the `qUnleashed` folder in
/// the chosen folder, in each Documents folder, and in the support folder -
/// whether or not it exists, and without creating one.
///
/// For what must never be deleted with the app's settings and cache: the
/// folder in use today is one of these, and so is one the app wrote to before
/// a drive went away or a choice changed.
Future<List<io.Directory>> possibleDocumentsRoots() async => [
  for (final parent in [
    ?_debugDocumentsRoot,
    for (final candidate in await _candidates()) candidate.parent,
  ])
    io.Directory(pathJoin([parent.path, kAppDocumentsFolderName])),
];

Future<io.Directory> _appFolderIn(io.Directory parent) async {
  final dir = io.Directory(pathJoin([parent.path, kAppDocumentsFolderName]));
  await dir.create(recursive: true);
  return dir;
}

Future<DocumentsRoot>? _resolved;

/// What this file has already said, so it says each thing once.
///
/// `appDocumentsDirectory` runs on every file operation and [_resolved] holds
/// a *success* only, so a machine where resolution keeps failing - a standing
/// Android storage denial is the live case - re-walks the chain per operation.
/// Without this bound that is a line per operation, which is ADR 0013 §5
/// exactly: one looping site became 94 % of a release's volume and the burst
/// client-discarded two of every three real errors.
///
/// Keyed on the cause as well as the subject, so a candidate that first fails
/// `errno 2` and later fails on a permission change is reported twice - once
/// per diagnosis - rather than once under whichever came first.
final Set<String> _reported = {};

/// Whether [key] has not been said, **and the line will actually go out**.
///
/// The second half is the whole reason this is a function. `LogService.caught`
/// is `console: infoOn`, which folds to false in release, and `_announce`
/// returns silently while `keptSink` is null — which it is whenever the
/// diagnostics switch is off. Latching first would therefore spend the key on
/// a line nobody received, so a user who turns reporting on mid-session would
/// get permanent silence for every key already burnt.
///
/// This is not a hypothetical. flipperlib's `Log.warnOnce` carries the same
/// guard and its doc records five hand-rolled copies in
/// `transport/ble/linux.dart` that all had this exact bug. Porting that
/// mechanism up into `LogService` — and retiring this ledger along with
/// `_RasterIconCache._recorded` — is #509.
bool _saidOnce(String key) {
  if (LogService.keptSink == null) return false;
  return _reported.add(key);
}

/// The app's folder, created, with the reason it is where it is.
///
/// Memoised on success and **not** on failure. A rejected resolution is not a
/// permanent fact: on Android it is a permission the user can still grant from
/// system settings, and on desktop a disconnected drive can come back. Cached,
/// the first launch's failure would outlive its cause for the life of the
/// process.
Future<DocumentsRoot> resolveDocumentsRoot() async {
  // Ahead of the memo, so a test may set the override after an earlier
  // resolution - see [debugUseDocumentsRoot].
  final override = _debugDocumentsRoot;
  if (override != null) {
    return DocumentsRoot._(
      await _appFolderIn(override),
      DocumentsRootKind.documents,
      choiceLost: false,
      remembered: false,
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
  (Object, StackTrace)? failure;
  var choiceLost = false;
  final candidates = await _candidates();
  // Read before the walk, because `markFallbackUsed` below changes it: this is
  // whether the install was *already* set up outside Documents, which is what
  // decides whether Documents was tried at all.
  final remembered = _documentsRootStore.usedFallback;

  for (final candidate in candidates) {
    final io.Directory dir;
    try {
      dir = await _appFolderIn(candidate.parent);
    } catch (e, st) {
      failure = (e, st);
      if (candidate.kind == DocumentsRootKind.chosen) choiceLost = true;
      _reportRejected(candidate, e, st);
      continue;
    }

    // Outside the `try` on purpose. In there, a folder that *was* created and
    // then failed its bookkeeping would be discarded and reported as one that
    // "cannot hold the app folder" - a false message about a working folder,
    // and on the last candidate it would break every storage feature on
    // exactly the machines this change exists for. `persistSetting` never
    // throws today, so this is a trap rather than a bug; the cost of not
    // setting it is one line.
    if (candidate.kind == DocumentsRootKind.fallback) {
      if (!remembered) {
        // The transition, and only the transition. `warn` alerts, and this is
        // the launch that discovered the fault - the one worth looking at.
        //
        // Continuing in the fallback says nothing. It is not a failed
        // operation but a steady state, which `caught_budget_test`'s own rule
        // calls commentary, and a `warn` per launch for the life of an install
        // is the alert nobody can act on. The notice on Settings → Storage is
        // what tells the user, every launch, which is where that belongs.
        LogService.warn(
          '[Paths] keeping files in "${dir.path}": no Documents folder on '
          'this machine would hold one',
        );
      }
      await _documentsRootStore.markFallbackUsed();
    }
    return DocumentsRoot._(
      dir,
      candidate.kind,
      choiceLost: choiceLost,
      remembered: remembered,
    );
  }

  // Nowhere worked, or there was nowhere to try. The throw is the contract
  // every caller already handles, and it carries the real error rather than
  // one invented here: the folder is still the right answer to "where does
  // this go", the OS is what refuses, and the refusal arrives at the operation
  // the user started.
  if (failure != null) {
    Error.throwWithStackTrace(failure.$1, failure.$2);
  }
  throw io.FileSystemException(
    'no candidate directory for $kAppDocumentsFolderName',
  );
}

/// Records a candidate the OS would not let the app folder be created under.
///
/// The diagnostic #514 is about: QUNLEASHED-5 arrived from three Windows
/// installs for seven weeks and nothing said *which* candidate produced the
/// path, so "the known folder failed and the environment guess is broken" and
/// "the known folder answered the broken folder" were indistinguishable from a
/// report. The kind is in the line for the same reason.
///
/// `caught` for every kind, including a folder the user picked. One rule, and
/// it is ADR 0013 §5's: the level is the audience. A losing candidate is the
/// chain working, and when the loser was the user's own pick they are told at
/// once by `storageRootPickRefused` - so a `warn` there would alert a
/// developer about a read-only USB stick the user has already seen and can
/// retry. The one `warn` in this file is the fallback transition, which is a
/// state the user is now living in that the app cannot fix by itself.
void _reportRejected(_Candidate candidate, Object error, StackTrace stack) {
  if (!_saidOnce('${_dedupKey(candidate.parent)}|${error.runtimeType}')) return;
  LogService.caught(
    '[Paths] ${candidate.kind.name} folder "${candidate.parent.path}" '
    'cannot hold the app folder: ${LogService.describe(error, stack)}',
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
/// surfaces that hang off this path can say why they are empty. Before, this
/// bare `await` was the single place a denied `MANAGE_EXTERNAL_STORAGE` went to
/// die, for every storage path in the app.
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
/// Returns whether the choice was **persisted**. False means it applies to
/// this process and is gone at the next launch, which the caller has to say:
/// the alternative is a confirmation promising a folder the app will have
/// forgotten by morning, with the user's newest keys left in it.
///
/// **A remembered fallback is forgotten here.** Left set, the support folder
/// stays ahead of Documents for ever, so a chosen folder that later fails
/// skips Documents entirely and the notice blames a Documents folder that may
/// be perfectly healthy. The continuity that flag protects is spent the moment
/// the user picks, because choosing moves nothing.
///
/// **Files already written to a fallback are not moved.** Deliberately out of
/// scope for #514: a move is a recursive copy with its own failure modes and
/// its own surface, and the alternative to doing it badly is saying so.
Future<bool> chooseDocumentsRoot(io.Directory parent) async {
  final persisted = await _documentsRootStore.choose(parent.path);
  await _documentsRootStore.forgetFallback();
  _resolved = null;
  _reported.clear();
  return persisted;
}

/// Clears this file's process-wide state.
///
/// The resolved root, the say-once set and the store's caches are library
/// statics with no owner, which is the shape CLAUDE.md devotes an anti-pattern
/// to. `test/flutter_test_config.dart` calls this for the same reason it
/// resets `LogService`'s line fold.
///
/// The two debug seams are **not** cleared here, and that is the difference
/// between this and the other five resets. Ten files install
/// [debugUseDocumentsRoot] and most do it in `setUpAll`, several through
/// `archive_fakes.dart`'s `useTempArchiveRoot`, so a per-test reset would pull
/// the folder out from under every case but the first.
@visibleForTesting
void debugForgetDocumentsRoot() {
  _resolved = null;
  _reported.clear();
  _documentsRootStore.debugReset();
}

/// Remembers which folder the app writes into, across launches.
///
/// Two facts and not one path. The folder the user picked is a choice and is
/// worth nothing to report; a fallback that was used is not a choice but still
/// has to outlive the process, for the reason `_candidates` gives where it
/// orders them.
///
/// The fallback is a bool rather than its path because there is exactly one
/// fallback and it is wherever `getApplicationSupportDirectory` says, which is
/// derived rather than remembered. Storing the path would let the two disagree.
///
/// Never throws. A store that will not open answers "no choice, no fallback",
/// which resolves the way a fresh install does rather than refusing to start.
class _DocumentsRootStore {
  _DocumentsRootStore._();

  static const String _chosenKey = 'storage.documents.root';
  static const String _fallbackKey = 'storage.documents.fallback_used';

  /// The folder the user picked, or null. Valid after [load].
  String? chosen;

  /// Whether this install has already resolved into the fallback. Valid after
  /// [load].
  bool usedFallback = false;

  Future<void>? _loading;

  /// Reads both keys in one pass, once.
  ///
  /// `PrefsReader` and not `getString(...)` plus `getBool(...)`, which is the
  /// shape this file had first: those are per-key casts over an already-open
  /// store, so one stored value of the wrong type throws and costs every key
  /// after it — and "after it" here was the flag that decides whether the app
  /// is set up outside Documents. Read separately, each needed its own catch
  /// and its own say-once bound, and a single shared bound then meant a
  /// failing `chosen` silenced the *different* sentence the flag's own failure
  /// should have printed. `permissions/center.dart` is the precedent, with the
  /// same comment and the same reason.
  ///
  /// Memoised on success and not on failure, like [resolveDocumentsRoot] and
  /// for the same reason: a store that opens later still honours the choice.
  Future<void> load() => _loading ??= _loadOnce();

  Future<void> _loadOnce() async {
    try {
      final reader = PrefsReader(await SharedPreferences.getInstance());
      final stored = reader.orNull<String>(_chosenKey);
      chosen = (stored == null || stored.isEmpty) ? null : stored;
      usedFallback = reader.or<bool>(_fallbackKey, false);
      // Says once, at `warn`, which keys it ignored - including the case that
      // used to be invisible, a value of the wrong type under one key while
      // the other reads fine.
      reader.report('[Paths]');
    } catch (e, st) {
      _loading = null;
      // Bounded by the same ledger as the rest of this file, because nothing
      // caches a failure and `_candidates` is re-entered per file operation
      // while resolution keeps failing.
      if (_saidOnce('prefs|${e.runtimeType}')) {
        LogService.caught(
          '[Paths] preferences unreadable, so the app resolves as a fresh '
          'install would: ${LogService.describe(e, st)}',
        );
      }
    }
  }

  /// Records the user's choice, and answers whether it will survive a restart.
  ///
  /// `persistSetting`'s bool is read rather than dropped, because its own doc
  /// reserves it for "the caller that has a second, durable copy to keep in
  /// step" and here that copy is the user's files. A refused write means this
  /// process writes into the picked folder and the next launch resolves
  /// somewhere else, leaving the newest keys in a folder the app no longer
  /// looks at.
  Future<bool> choose(String path) async {
    chosen = path;
    return persistSetting(
      'the folder qUnleashed keeps its files in',
      (prefs) => prefs.setString(_chosenKey, path),
    );
  }

  /// Records that the fallback is in use. Idempotent.
  Future<void> markFallbackUsed() async {
    if (usedFallback) return;
    final persisted = await persistSetting(
      'that qUnleashed is keeping its files outside Documents',
      (prefs) => prefs.setBool(_fallbackKey, true),
    );
    // Cached only when it stuck. Cached regardless, a refused write would stop
    // this process retrying it, and the next launch would prefer Documents
    // again and split the user's files across two folders - the harm this flag
    // is persisted to prevent. `persistSetting` has already said so at `warn`.
    if (persisted) usedFallback = true;
  }

  /// Forgets that the fallback was used, because a choice supersedes it.
  Future<void> forgetFallback() async {
    usedFallback = false;
    await persistSetting(
      'that qUnleashed is no longer set up outside Documents',
      (prefs) => prefs.remove(_fallbackKey),
    );
  }

  /// Drops the caches, for a test. The stored values are left alone —
  /// `SharedPreferences.setMockInitialValues` is what controls those.
  @visibleForTesting
  void debugReset() {
    chosen = null;
    usedFallback = false;
    _loading = null;
  }
}

/// The one instance, which this file reaches through.
///
/// A library-level final rather than a parameter threaded through every path
/// helper, for the reason `storageAskedStore` gives: these functions are
/// reached from the home-screen widget's isolate and from dozens of unit
/// tests, and none of them has a composition root to be handed one by.
///
/// Private, with a private type, because `paths.dart` re-exports this library
/// and a public one let importers call `choose()` directly — which persists a
/// folder without clearing [_resolved], so the app would write to the old one
/// for the life of the process while the setting said otherwise.
/// [chooseDocumentsRoot] is the function that holds that invariant, and
/// nothing should be able to go around it.
final _DocumentsRootStore _documentsRootStore = _DocumentsRootStore._();
