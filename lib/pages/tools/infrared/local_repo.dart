import 'dart:async';
import 'dart:io' as io;
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../../../components/archive_unpack.dart';
import '../../../components/path.dart';
import '../../../services/http/app_http.dart';
import '../../../services/localization/l10n.dart';
import '../../../services/logging.dart';
import '../../../services/storage/paths.dart';

class IrLibDownloadProgress {
  IrLibDownloadProgress({
    required this.stage,
    this.received = 0,
    this.total = 0,
    this.extracted = 0,
    this.totalFiles = 0,
  });

  final String stage;
  final int received;
  final int total;
  final int extracted;
  final int totalFiles;

  bool get isExtracting => totalFiles > 0;

  double get fraction {
    if (totalFiles > 0) {
      return (extracted / totalFiles).clamp(0.0, 1.0);
    }
    if (total > 0) {
      return (received / total).clamp(0.0, 1.0);
    }
    if (received > 0) {
      final mb = received / (1024 * 1024);
      return (mb / (mb + 8)).clamp(0.02, 0.92);
    }
    return 0.0;
  }
}

class IrLibLocalRepo {
  IrLibLocalRepo();

  static io.Directory? _cachedRoot;

  /// Serialises everything that moves the library or its staging trees.
  ///
  /// A page builds its own controller, so a second page opened during a
  /// refresh brings a second repo along, and these are process-wide
  /// directories. Two refreshes at once shared one staging path, so the later
  /// one deleted the tree the earlier was still unpacking into - and the
  /// unpack does not notice, because its created-directory cache will not
  /// re-make a parent it has already seen, so entries land in `skipped` and,
  /// if few enough clear the tolerance, a truncated library is sworn in as a
  /// whole one. A delete racing a refresh did the same.
  ///
  /// Held across the whole of a refresh or a delete, so they queue rather than
  /// interleave.
  static Future<void> _chain = Future<void>.value();

  static Future<T> _exclusive<T>(Future<T> Function() body) {
    final previous = _chain;
    final released = Completer<void>();
    _chain = released.future;
    return previous.then((_) => body()).whenComplete(released.complete);
  }

  /// Points the library at [dir] for the duration of a test, and clears the
  /// process-wide state so one test cannot strand the next — the queue, the
  /// memoised startup pass, and the stranded path a recovery recorded.
  @visibleForTesting
  static void debugUseRoot(io.Directory? dir) {
    _cachedRoot = dir;
    _chain = Future<void>.value();
    _startupPass = null;
    _stranded.value = null;
  }

  Future<io.Directory> resolveRoot() async {
    final cached = _cachedRoot;
    if (cached != null) return cached;
    final dir = await irLibRepositoryDirectory();
    _cachedRoot = dir;
    return dir;
  }

  /// Whether there is a library on disk. A plain read, and worth keeping one.
  ///
  /// It used to repair an interrupted refresh on the way past, which meant a
  /// method that reads as a query renamed trees and ran recursive deletes.
  /// [recoverStranded] runs at startup instead, so by the time anything asks
  /// this, the repair has already happened.
  ///
  /// A library the OS will not let this process list reads as absent rather
  /// than throwing. The library sits inside the resources folder in Android's
  /// shared storage, and a run without MANAGE_EXTERNAL_STORAGE is told it is
  /// there and then refused the listing with errno 1. A query returning bool
  /// has no third answer, and absent is the one that matches what the app can
  /// do with what it found.
  ///
  /// Kept at `caught` because it is the account of why the page offers to
  /// download a library that is already on disk. The user is told as well
  /// now: #351 added the storage notice beside `_StrandedNotice` in
  /// `settings_dialog.dart`, which says the folder cannot be read and offers
  /// to fix it. This line is still what connects the two for a reader of a
  /// bug report.
  ///
  /// The listing only. A resources folder this process cannot even create
  /// still throws out of `resolveRoot`, where `appDocumentsDirectory` does
  /// not branch on what `ensureAndroidStoragePermission` answered - so this
  /// covers the half of a denied permission that reaches a folder already on
  /// disk, not all of it. The answer itself is no longer discarded; it goes
  /// to `PermissionCenter`, which is what draws the notice.
  Future<bool> exists() async {
    final dir = await resolveRoot();
    if (!await dir.exists()) return false;
    try {
      // isEmpty cancels after the first entry, so this is the same single
      // read as the loop it replaced.
      return !await dir.list(followLinks: false).isEmpty;
    } on io.PathAccessException catch (e) {
      // What was decided, and then the exception - which already carries the
      // folder and the errno, so neither is restated here.
      LogService.caught('[IrLib] reading the library as absent: $e');
      return false;
    } on io.PathNotFoundException {
      // The library went away between the two calls above. Absent is the
      // right answer to that race, and there is nothing worth keeping.
      return false;
    }
  }

  Future<DateTime?> lastModified() async {
    final dir = await resolveRoot();
    if (!await dir.exists()) return null;
    try {
      final stat = await dir.stat();
      return stat.modified;
    } catch (_) {
      return null;
    }
  }

  Future<void> deleteAll() async {
    final dir = await resolveRoot();
    // Under the lock: a delete that ran beside a refresh took the staging tree
    // out from under its unpack.
    await _exclusive(() => _deleteAll(dir));
  }

  static Future<void> _deleteAll(io.Directory dir) async {
    // Sidecars first, the library last. The other order leaves root missing
    // while .superseded still stands - the exact signature recoverInterrupted
    // reads as an interrupted swap - so anything that stopped the delete part
    // way through would hand the previous library back as though nothing had
    // been asked for.
    for (final target in [
      _sidecar(dir, _kIncomingSuffix),
      ...await _supersededTrees(dir),
      dir,
    ]) {
      if (!await target.exists()) continue;
      try {
        await target.delete(recursive: true);
      } on io.PathNotFoundException {
        continue;
      }
    }
    // The stranded tree is one of the sidecars above, so the record now names
    // a directory this just removed. Leaving it would have the dialog tell the
    // user their library is safe somewhere, moments after they deleted it.
    _stranded.value = null;
  }

  Future<io.Directory> download({
    required String owner,
    required String repo,
    required String branch,
    String token = '',
    void Function(IrLibDownloadProgress)? onProgress,
  }) async {
    final root = await resolveRoot();
    await recoverInterrupted(root);
    return _exclusive(() async {
      // Built beside the library rather than over it. The old one stays whole
      // and usable until there is a complete replacement to put in its place -
      // a refresh that fails for any reason now costs the user nothing, where
      // before it cost them the library they already had.
      final incoming = _sidecar(root, _kIncomingSuffix);
      // Not redundant with the recovery above: that one logs and carries on when
      // a delete fails, so a tree it could not clear would otherwise be unpacked
      // straight over.
      if (await incoming.exists()) await incoming.delete(recursive: true);
      await incoming.create(recursive: true);

      onProgress?.call(IrLibDownloadProgress(stage: l10n.irDownloading));

      final url = Uri.parse(
        'https://codeload.github.com/$owner/$repo/zip/refs/heads/$branch',
      );
      final tempDir = await getTemporaryDirectory();
      final sep = io.Platform.pathSeparator;
      final tempZip = io.File(
        '${tempDir.path}$sep$kIrDownloadTempPrefix'
        '${DateTime.now().millisecondsSinceEpoch}.zip',
      );
      var received = 0;
      var total = 0;
      await AppHttp.downloadToFile(
        url,
        tempZip.path,
        headers: {
          io.HttpHeaders.userAgentHeader: 'qunleashed-irlib',
          if (token.trim().isNotEmpty)
            io.HttpHeaders.authorizationHeader: 'Bearer ${token.trim()}',
        },
        onProgress: (bytes, totalBytes) {
          received = bytes;
          total = totalBytes ?? 0;
          onProgress?.call(
            IrLibDownloadProgress(
              stage: l10n.irDownloading,
              received: received,
              total: total,
            ),
          );
        },
      );

      onProgress?.call(
        IrLibDownloadProgress(
          stage: l10n.irUnpacking,
          received: received,
          total: total,
        ),
      );

      try {
        await _unpackInIsolate(
          zipPath: tempZip.path,
          rootPath: incoming.path,
          sep: sep,
          onProgress: (extracted, totalFiles, done) {
            onProgress?.call(
              IrLibDownloadProgress(
                stage: done ? l10n.irDone : l10n.irUnpacking,
                received: received,
                total: total,
                extracted: extracted,
                totalFiles: totalFiles,
              ),
            );
          },
        );
      } finally {
        if (await tempZip.exists()) {
          try {
            await tempZip.delete();
          } catch (_) {}
        }
      }

      await swapIn(root, incoming);
      return root;
    });
  }

  static const String _kIncomingSuffix = '.incoming';
  static const String _kSupersededPrefix = '.superseded';

  /// A name no other swap will pick.
  ///
  /// One fixed name meant the tree being deleted in the background and the
  /// destination the next swap renames into were the same path. A delete that
  /// failed part way - one locked file is enough, and a blocked recursive
  /// delete removes what it reached before it stopped - then left something
  /// standing there, and every later refresh died renaming onto it. That is
  /// not recoverable by retrying: it wedges the library until someone finds a
  /// hidden directory and removes it by hand. A fresh name each time means a
  /// leftover can only ever be swept up, never collided with.
  static io.Directory _freshSuperseded(io.Directory root) => io.Directory(
    '${root.path}$_kSupersededPrefix.${DateTime.now().microsecondsSinceEpoch}',
  );

  /// Every superseded tree beside the library, newest first.
  ///
  /// Throws whatever the listing throws, the `PathAccessException` a
  /// shared-storage folder gives a run with no MANAGE_EXTERNAL_STORAGE
  /// included. Deliberately not answered here, because the two callers want
  /// different things from a folder that will not open. `_recoverInterrupted`
  /// has nothing to repair and says so; `_deleteAll` lets it out, because its
  /// order is load-bearing - sidecars first, the library last - and a short
  /// list would take the library out while leaving the trees that make the
  /// next recovery pass hand it straight back, which is the one signature its
  /// own comment is written to avoid.
  ///
  /// A partial read is not returned either, and is no safer than none: the
  /// newest of a partial list is not the newest tree, so a restore would swear
  /// in an older library and the pass after it - seeing a root in place - would
  /// sweep up the real one as a leftover.
  static Future<List<io.Directory>> _supersededTrees(io.Directory root) async {
    final parent = root.parent;
    if (!await parent.exists()) return const [];
    final prefix = '${basename(root.path)}$_kSupersededPrefix';
    final found = <io.Directory>[];
    await for (final entity in parent.list(followLinks: false)) {
      if (entity is io.Directory && basename(entity.path).startsWith(prefix)) {
        found.add(entity);
      }
    }
    found.sort((a, b) => b.path.compareTo(a.path));
    return found;
  }

  /// [_supersededTrees], or null when the folder would not open.
  ///
  /// A permission the user declined, not a library that is broken: Android
  /// answers exists() on the resources folder in shared storage and then
  /// refuses the listing with errno 1. It used to leave `_recoverInterrupted`
  /// as a throw, which `guarded` reported as a failed ambient service
  /// (QUNLEASHED-J) - and which broke the IR page for the rest of the session,
  /// whose controller awaited the same memoised pass with no catch of its own.
  ///
  /// Only here, and only this exception. `_deleteAll` needs the throw for the
  /// reason [_supersededTrees] gives, and ENOTDIR - `irlib` left as a file by a
  /// failed unpack - EIO from a dying card and a descriptor leak anywhere else
  /// in the process all reach the same `list`. None of those is a declined
  /// permission, and answering "nothing to do" to a dying card would be this
  /// app's own defect, so they stay uncaught and stay reported.
  static Future<List<io.Directory>?> _supersededTreesIfReadable(
    io.Directory root,
  ) async {
    try {
      return await _supersededTrees(root);
    } on io.PathAccessException catch (e) {
      LogService.caught('[IrLib] leaving the library untouched: $e');
      return null;
    }
  }

  /// Where the staging trees live: beside the library, never inside it.
  ///
  /// Beside matters. Staging in the OS temp directory would read as tidier and
  /// is the natural thing to reach for, but it can land on a different mount —
  /// plausible on Android — and dart:io's rename does not copy across
  /// filesystems, it fails EXDEV outright. Staging stays on the volume it is
  /// going to land on.
  static io.Directory _sidecar(io.Directory root, String suffix) =>
      io.Directory('${root.path}$suffix');

  /// Puts the superseded tree back where the library belongs.
  ///
  /// Returns whether it landed. Both the rollback inside [swapIn] and the
  /// repair in [recoverInterrupted] are this same move, and the caller has to
  /// know whether it worked: at that moment the superseded tree is the only
  /// copy of the library there is.
  static Future<bool> _restoreSuperseded(
    io.Directory root,
    io.Directory superseded,
  ) async {
    try {
      await superseded.rename(root.path);
      return true;
    } catch (e) {
      LogService.error('[IrLib] could not put the library back: $e');
      return false;
    }
  }

  /// Puts a freshly unpacked tree in place of the library.
  ///
  /// Three renames rather than the one this reads like it should need: no
  /// platform will rename a directory onto a populated one. Windows throws
  /// PathExistsException — for an empty destination as well — and POSIX
  /// `rename(2)` replaces only an empty directory and fails ENOTEMPTY
  /// otherwise, which is exactly the state the old library is in. So the old
  /// tree is moved aside first, and all three are metadata operations.
  ///
  /// Deleting the superseded tree is the expensive part, and it is what used
  /// to be on the critical path. It runs unawaited afterwards, and a run that
  /// dies before it finishes leaves a directory [recoverInterrupted] clears
  /// next time.
  static Future<void> swapIn(io.Directory root, io.Directory incoming) async {
    // Named for this swap alone, so it cannot be the tree a previous swap is
    // still deleting in the background. Nothing has to be cleared first.
    final superseded = _freshSuperseded(root);

    final hadLibrary = await root.exists();
    if (hadLibrary) await root.rename(superseded.path);
    try {
      await incoming.rename(root.path);
    } catch (_) {
      // The only moment there is no library at all. Put the old one back
      // rather than leave the user with nothing, and let the original failure
      // be the one that surfaces.
      if (hadLibrary && !await root.exists()) {
        // Records it here too, not only in recovery. This is the moment the
        // library is stranded, and nothing retries until the next launch —
        // the log line that used to be the only signal reaches no console on a
        // release build.
        if (!await _restoreSuperseded(root, superseded)) {
          _stranded.value = superseded;
        }
      }
      rethrow;
    }

    // The library is demonstrably back where it belongs, so whatever an
    // earlier pass stranded is no longer where the user should look. Cleared
    // here rather than by re-running recovery, which would race the delete
    // below over this swap's own superseded tree.
    _stranded.value = null;

    if (!hadLibrary) return;
    unawaited(
      superseded.delete(recursive: true).catchError(
        (Object e) {
          // Costs disk, not correctness: the tree is named for this swap, so
          // a leftover is swept up by the next recovery rather than collided
          // with. Failing a finished download over it would be worse.
          LogService.error('[IrLib] could not remove the old library: $e');
          return superseded;
        },
        // Narrow, so a fault in this path is not quietly turned into a no-op
        // by a handler meant for the filesystem refusing a delete.
        test: (Object e) => e is io.FileSystemException,
      ),
    );
  }

  /// Repairs an interrupted refresh wherever the library actually lives.
  ///
  /// The startup entry point: called from `bootstrapAmbientServices`, so a
  /// refresh killed mid-swap is put right before anything reads the library as
  /// absent — Settings → Storage included, which otherwise reports its size as
  /// zero. [recoverInterrupted] takes a root so the swap helpers stay testable
  /// against a temp directory; this resolves the real one.
  ///
  /// Memoised, and awaited by [IrLibController.initialize] as well as fired at
  /// launch. The launch call is unawaited and reaches the Android storage
  /// permission on its way to the root, which can sit on a full-screen settings
  /// page until the user answers — so "startup already did it" is not something
  /// a page opening can assume. Anyone who needs the answer awaits the same
  /// future rather than starting a second pass.
  ///
  /// A pass that failed or could not look is not kept: the permission refused
  /// at launch may have been given since, and the next one to ask tries again.
  static Future<io.Directory?> recoverStranded() =>
      _startupPass ??= _recoverStranded();
  static Future<io.Directory?>? _startupPass;

  static Future<io.Directory?> _recoverStranded() async {
    try {
      return await recoverInterrupted(await IrLibLocalRepo().resolveRoot());
    } catch (_) {
      _startupPass = null;
      rethrow;
    }
  }

  /// Where an interrupted refresh left the library when it could not be put
  /// back, or null when there is nothing to report.
  ///
  /// Process-wide and observable. The pass that finds it runs at startup, long
  /// before there is a page to tell, and a refresh can strand one while the
  /// dialog showing it is already open.
  static ValueListenable<io.Directory?> get strandedLibrary => _stranded;
  static final ValueNotifier<io.Directory?> _stranded = ValueNotifier(null);

  /// Repairs whatever a process that died mid-refresh left behind.
  ///
  /// The swap is only as atomic as two renames back to back, so there is a
  /// window — short, but not nothing — where the library has been moved aside
  /// and its replacement is not yet in place. Dying there is the one case that
  /// loses data, so it is the one checked first.
  /// Returns where the library was left when it could not be put back, so a
  /// caller can act on it without reading the shared record.
  ///
  /// Under the lock, where it used to decline if a refresh held it. Declining
  /// meant two passes could run at once — the startup one against a download's
  /// own — and the loser would record a strand the winner had already repaired,
  /// leaving the dialog pointing at a directory that no longer exists.
  /// Queueing instead also means the staging tree it sweeps is genuinely
  /// leftover rather than one a refresh is still unpacking into.
  static Future<io.Directory?> recoverInterrupted(io.Directory root) =>
      _exclusive(() => _recoverInterrupted(root));

  static Future<io.Directory?> _recoverInterrupted(io.Directory root) async {
    final incoming = _sidecar(root, _kIncomingSuffix);

    final superseded = await _supersededTreesIfReadable(root);
    // Nothing can be repaired or swept without the listing, and the record has
    // to survive: clearing it would take the notice off the settings dialog
    // while the tree it names is still the only copy of the library on disk.
    // The first pass runs before anything else, so there the record is still
    // null and the two readings coincide; what this protects is the passes
    // after it, download()'s and the next page's, which reach here with a
    // strand already on the dialog.
    if (superseded == null) {
      _startupPass = null;
      return _stranded.value;
    }

    // The newest is the one the interrupted swap set aside; anything older is
    // a background delete that never finished.
    io.Directory? kept;
    if (!await root.exists() && superseded.isNotEmpty) {
      final live = superseded.first;
      if (await _restoreSuperseded(root, live)) {
        LogService.info(
          '[IrLib] put the library back after an interrupted swap',
        );
      } else {
        // It is the only copy of the library there is, which is the whole
        // reason the restore was being attempted. Leaving it costs disk and
        // the next run tries again; deleting it is the one thing this routine
        // must never do - and a failed recursive delete is not a no-op either,
        // since one locked file stops it having already removed what it
        // reached first.
        kept = live;
      }
    }

    final leftovers = [
      incoming,
      for (final tree in superseded)
        if (tree.path != kept?.path) tree,
    ];

    // A restore consumes the tree it moved, so it is gone by now.
    for (final leftover in leftovers) {
      if (!await leftover.exists()) continue;
      try {
        await leftover.delete(recursive: true);
      } catch (e) {
        LogService.error('[IrLib] could not clear ${leftover.path}: $e');
      }
    }

    _stranded.value = kept;
    return kept;
  }

  /// Inflates the IR database zip and writes every entry to disk inside a
  /// background isolate. Unpacking thousands of files must never block the UI
  /// isolate; progress is streamed back over a [SendPort].
  static Future<void> _unpackInIsolate({
    required String zipPath,
    required String rootPath,
    required String sep,
    required void Function(int extracted, int totalFiles, bool done) onProgress,
  }) async {
    final receivePort = ReceivePort();
    final errorPort = ReceivePort();
    final done = Completer<void>();

    receivePort.listen((msg) {
      if (msg is _UnpackTick) {
        onProgress(msg.extracted, msg.totalFiles, false);
        return;
      }
      if (msg is! _UnpackResult || done.isCompleted) return;

      final tally = msg.tally;
      if (tally.skipped > 0 || tally.dropped > 0) {
        // Once per unpack, not once per file. Only skipped is loss - an
        // entry that resolved and could not be written, or one with no name
        // at all - so this can fire on a clean run, and dropped reaches the
        // user nowhere: failureFor below never mentions it.
        LogService.warn(
          '[IrLib] unpacked ${tally.extracted}, skipped ${tally.skipped}, '
          'dropped ${tally.dropped} (first: ${tally.firstError})',
        );
      }

      // Deciding here rather than in the isolate: this side owns the Completer
      // and the only localized vocabulary in the flow, so the isolate stays a
      // worker that reports what happened instead of throwing a hardcoded
      // English sentence at the user through StateError.toString().
      final failure = failureFor(tally, msg.totalFiles);
      if (failure != null) {
        done.completeError(StateError(l10n.irUnpackFailed(failure)));
        return;
      }
      onProgress(tally.extracted, msg.totalFiles, true);
      done.complete();
    });
    errorPort.listen((msg) {
      if (done.isCompleted) return;
      final error = (msg is List && msg.isNotEmpty) ? msg.first : msg;
      done.completeError(StateError(l10n.irUnpackFailed('$error')));
    });

    final isolate = await Isolate.spawn(
      _unpackIsolateEntry,
      _UnpackArgs(zipPath, rootPath, sep, receivePort.sendPort),
      onError: errorPort.sendPort,
      errorsAreFatal: true,
      debugName: 'irlib-unpack',
    );

    try {
      await done.future;
    } finally {
      isolate.kill(priority: Isolate.beforeNextEvent);
      receivePort.close();
      errorPort.close();
    }
  }

  /// How many unwritable entries a successful unpack may hide.
  ///
  /// The per-entry handler exists so a few pathological names do not cost the
  /// user the whole library. Past that the cause is systemic - a full disk, a
  /// revoked permission - and the result is a truncated library replacing the
  /// good one [download] already deleted, so it has to fail as loudly as it
  /// used to. Floor and share both matter: a fixed count alone hair-triggers
  /// on a small archive, a share alone lets a big library lose hundreds of
  /// files quietly.
  static const int _skipFloor = 10;
  static const double _skipShare = 0.01;

  /// Why [tally] should be reported as a failure, or null if it succeeded.
  ///
  /// Public so the policy can be tested directly: it is the one piece of this
  /// flow that decides whether the user keeps a library or gets an error, and
  /// it runs on the far side of an isolate boundary from everything else.
  static String? failureFor(UnpackTally tally, int totalFiles) {
    final resolved = tally.extracted + tally.skipped;
    if (resolved == 0) {
      return totalFiles == 0
          ? 'the archive contained no files'
          : 'none of $totalFiles entries resolved inside the library root';
    }
    if (tally.extracted == 0) {
      return 'all $resolved entries failed to write '
          '(first: ${tally.firstError})';
    }
    if (tally.skipped > _skipFloor && tally.skipped > resolved * _skipShare) {
      return '${tally.skipped} of $resolved entries failed to write '
          '(first: ${tally.firstError})';
    }
    return null;
  }

  /// Writes every file entry of [archive] under [rootPath], skipping the ones
  /// the filesystem refuses instead of abandoning the whole library.
  ///
  /// Entries [resolveWrappedArchivePath] declines - the wrapper folder itself,
  /// anything beside it rather than inside it, or a `..` traversal - are
  /// counted as dropped. That is the name check working, not a failure.
  ///
  /// A single entry can fail for reasons no name check can predict: a reserved
  /// device name like `CON` on Windows, a full disk, or a collision with
  /// something the archive itself already wrote there. Any one of those used to
  /// abort the import of the whole library.
  ///
  /// Every file entry the decoder produced is counted, so
  /// `extracted + skipped + dropped` is that number exactly.
  ///
  /// Consumes [archive]: each entry's decompressed bytes are released once
  /// written, so the entries are empty when this returns.
  static UnpackTally unpackWrappedArchiveTo(
    Archive archive,
    String rootPath, {
    required String separator,
    void Function(int extracted)? onProgress,
  }) {
    // createSync(recursive: true) is not free when the directory is already
    // there, and the library holds far more files than folders, so calling it
    // per file spent most calls re-creating directories that existed. Only
    // successful calls are recorded, so a failure that later clears is retried
    // rather than remembered as done.
    final createdDirs = <String>{};
    void ensureDir(String path) {
      if (createdDirs.contains(path)) return;
      io.Directory(path).createSync(recursive: true);
      createdDirs.add(path);
    }

    var extracted = 0;
    var skipped = 0;
    var dropped = 0;
    String? firstError;

    for (final entry in archive.files) {
      final outPath = entry.name.isEmpty
          ? null
          : resolveWrappedArchivePath(
              rootPath,
              entry.name,
              separator: separator,
            );

      if (!entry.isFile) {
        if (outPath == null) continue;
        try {
          ensureDir(outPath);
        } on io.FileSystemException {
          // A directory that cannot be created fails the files inside it, and
          // those are counted where they are written. Counting it here too
          // would put one loss in the tally twice.
        }
        continue;
      }

      // ZipDecoder does not throw on an entry whose local header it cannot
      // read: it yields a nameless, empty ArchiveFile. That is a file lost to
      // corruption, so it is a skip - not a name the check declined - and
      // counting it is what keeps extracted + skipped + dropped equal to the
      // number of file entries the decoder produced.
      if (entry.name.isEmpty) {
        skipped += 1;
        firstError ??= '<unnamed>: the archive entry could not be read';
        continue;
      }
      if (outPath == null) {
        dropped += 1;
        continue;
      }

      var wrote = false;
      try {
        final file = io.File(outPath);
        ensureDir(file.parent.path);
        // Deliberately unflushed. An fsync per file dominated this loop:
        // 2.10ms per entry against 0.33ms without one, measured on Windows
        // over 2,000 files. It bought nothing - the zip is re-downloadable,
        // and an interrupted unpack already leaves a partial tree that the
        // next run deletes outright.
        file.writeAsBytesSync(entry.readBytes()!);
        // readBytes caches the inflated bytes on the entry and nothing frees
        // them, so without this the whole decompressed library is live at once
        // - measured at ~37MB of RSS for a 30MB library, in a spawned isolate,
        // for nothing. clear() only drops the two content references;
        // closeSync() would close the zip's single shared handle and make
        // every later entry read zeros.
        entry.clear();
        extracted += 1;
        wrote = true;
      } on io.FileSystemException catch (e) {
        // Narrow on purpose. Every failure this tolerance is for is a
        // FileSystemException; catching Object here would fold an OOM or a
        // decoder bug into "the filesystem refused it" and keep looping.
        skipped += 1;
        firstError ??= '${entry.name}: $e';
      }
      // Outside the try: a throwing callback is the caller's bug, and counting
      // it as a refusal would put one entry in both totals.
      if (wrote) onProgress?.call(extracted);
    }

    return UnpackTally(
      extracted: extracted,
      skipped: skipped,
      dropped: dropped,
      firstError: firstError,
    );
  }

  static void _unpackIsolateEntry(_UnpackArgs args) {
    final send = args.sendPort;
    final input = InputFileStream(args.zipPath);
    try {
      final archive = ZipDecoder().decodeStream(input);
      final totalFiles = archive.files.where((f) => f.isFile).length;
      send.send(_UnpackTick(0, totalFiles));

      final tally = unpackWrappedArchiveTo(
        archive,
        args.rootPath,
        separator: args.sep,
        onProgress: (extracted) {
          if (extracted % 25 == 0) {
            send.send(_UnpackTick(extracted, totalFiles));
          }
        },
      );

      send.send(_UnpackResult(tally, totalFiles));
    } finally {
      input.closeSync();
    }
  }
}

class _UnpackArgs {
  _UnpackArgs(this.zipPath, this.rootPath, this.sep, this.sendPort);
  final String zipPath;
  final String rootPath;
  final String sep;
  final SendPort sendPort;
}

/// Progress while the loop runs. Deliberately carries nothing about failures:
/// those are only meaningful once the loop has finished, and a type that held
/// them here would invite a reader to trust a count that is always zero.
class _UnpackTick {
  _UnpackTick(this.extracted, this.totalFiles);
  final int extracted;
  final int totalFiles;
}

/// The single terminal message. Its arrival is what completes the operation.
class _UnpackResult {
  _UnpackResult(this.tally, this.totalFiles);
  final UnpackTally tally;
  final int totalFiles;
}
