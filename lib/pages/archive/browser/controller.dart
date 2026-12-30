import '../../../services/localization/l10n.dart';

import 'dart:async';
import 'dart:collection';
import 'dart:io' as io;

import 'package:crypto/crypto.dart';
import 'package:flipperlib/flipperlib.dart';
import 'package:flutter/foundation.dart';

import '../../../components/path.dart';
import '../../../services/flipper_activity.dart';
import '../../../services/progress_throttle.dart';
import '../../../services/storage/paths.dart';
import '../../../services/logging.dart';
import '../../../services/telemetry/traced.dart';
import '../../../services/exists_on_flipper.dart';

class RemoteEntry {
  RemoteEntry({
    required this.path,
    required this.size,
    required this.isDir,
    this.pending = false,
  }) : name = basename(path);

  /// Where it is on the Flipper. Its own, and not worked out from the folder
  /// on screen when it is needed: another one can be opened meanwhile. #718
  final String path;
  final String name;
  final int size;
  final bool isDir;

  /// Still arriving: the row stands for a transfer into this folder and is
  /// not an entry the Flipper has listed yet.
  final bool pending;

  bool get isHidden => name.startsWith('.');

  String get extension {
    final dot = name.lastIndexOf('.');
    return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
  }
}

/// A file about to be written over one that is already in the destination.
class FileConflict {
  const FileConflict({
    required this.name,
    required this.size,
    required this.existingSize,
    required this.siblings,
  });

  /// Path relative to the destination folder of the transfer.
  final String name;
  final int size;
  final int existingSize;

  /// Names in the folder the file lands in, there already or arriving with the
  /// same transfer, so a new name can be checked before it is tried. In lower
  /// case, because the card does not tell `a` from `A`.
  final Set<String> siblings;
}

enum ConflictAction { skip, replace, rename }

class ConflictChoice {
  const ConflictChoice.skip() : action = ConflictAction.skip, newName = null;
  const ConflictChoice.replace()
    : action = ConflictAction.replace,
      newName = null;
  const ConflictChoice.rename(String name)
    : action = ConflictAction.rename,
      newName = name;

  final ConflictAction action;
  final String? newName;
}

class ConflictResolution {
  const ConflictResolution({
    required this.choices,
    required this.skipIdentical,
  });

  /// One per conflict, in the order they were asked.
  final List<ConflictChoice> choices;

  /// Leave a file alone when its checksum matches the one being written.
  final bool skipIdentical;
}

/// Asked once per transfer, before anything is written. A null answer skips
/// every conflict, and so does having nobody to ask.
typedef ConflictResolver = Future<ConflictResolution?> Function(
  String destination,
  int items,
  List<FileConflict> conflicts,
);

/// What a folder on the Flipper holds, by name. Blind to case, as the card is.
typedef _Listing = Map<String, ({bool isDir, int size})>;

/// Thrown for a folder a transfer cannot work through, once the reason is
/// reported: whoever catches it has only to count what is left out.
class _LeftOut implements Exception {
  const _LeftOut();
}

class _Job {
  _Job({
    required this.item,
    required this.remote,
    required this.size,
    required this.run,
    this.finish,
    this.existing,
    this.sourceMd5,
  });

  /// The entry of the destination folder this file belongs to: the file
  /// itself, or the top-level folder it sits under.
  String item;
  String remote;
  final int size;
  final _Listing? existing;
  final Future<String?> Function()? sourceMd5;
  final Future<bool> Function(
    String target,
    void Function(double progress) onProgress,
  )
  run;

  /// What is left once the file is on the Flipper, written or there already: a
  /// move deletes its source.
  final Future<bool> Function()? finish;

  int? get existingSize {
    final hit = existing?[basename(remote)];
    return hit == null || hit.isDir ? null : hit.size;
  }
}

class _Outcome {
  final failed = <String>[];
  final skipped = <String>[];
  final failedItems = <String>{};
  final skippedItems = <String>{};

  /// The entries with at least one file that was written or moved, or was there
  /// already with the same content.
  final doneItems = <String>{};

  void fail(_Job job) {
    failed.add(job.remote);
    failedItems.add(job.item);
  }

  void skip(_Job job) {
    skipped.add(job.remote);
    skippedItems.add(job.item);
  }
}

class _Transfer {
  _Transfer({required this.dir, required this.upload, this.label});

  final String dir;
  final bool upload;
  final Map<String, RemoteEntry> pending = {};
  String? label;
  double progress = 0;

  /// The folders it writes into that were listed, and so need not be made.
  final there = <String>{};

  /// Completed by a cancel, for a wait that has to end on it.
  final stopped = Completer<void>();
  bool get cancelled => stopped.isCompleted;
  String? busy;
  double busyProgress = 0;
}

/// How directory contents are ordered. Folders are always grouped ahead of
/// files; the mode controls ordering within each group.
enum FileSortMode { name, size, type }

enum FileViewMode { list, grid }

class FileManagerController extends ChangeNotifier {
  FileManagerController({required this._client, String initialPath = '/ext'})
    : _path = initialPath;

  /// How long a cancelled read is given to stop arriving before the firmware
  /// is taken not to know about cancelling at all.
  static const _cancelAcknowledgement = Duration(seconds: 8);

  /// The most the firmware puts in one frame of a read answer. A file this
  /// small arrives whole in that frame and may be fetched beside anything;
  /// anything larger is a download of its own, and only one runs at a time.
  static const _oneFrame = 512;

  final FlipperClient _client;
  final _unacknowledged = Expando<bool>();
  final Map<String, Future<String?>> _downloads = {};
  bool _downloading = false;
  bool _disposed = false;
  String _path;
  bool _loading = false;
  String? _error;
  String? _lastFailure;
  List<RemoteEntry> _entries = const [];
  bool _showHidden = true;
  Future<void> _transfers = Future<void>.value();
  final Set<_Transfer> _active = {};
  _Transfer? _batch;
  FileSortMode _sortMode = FileSortMode.type;
  bool _sortAscending = true;
  FileViewMode _viewMode = FileViewMode.list;
  String _search = '';
  String? _lastRoot;

  FlipperClient get client => _client;
  String get path => _path;
  bool get loading => _loading;
  String? get error => _error;

  /// Why the last operation failed, in the device's own words.
  ///
  /// Separate from [error] because the two have different lifetimes. [error]
  /// describes the listing on screen, and a refresh replaces it. This
  /// describes something the user asked for - a delete, a rename, an upload -
  /// and a refresh is the *first* thing that follows one, so a field the
  /// refresh clears is one the page can never read. #110.
  ///
  /// Kept until the next failure. The page reads it beside the count it has
  /// already got, which is where the action ends.
  String? get lastFailure => _lastFailure;

  bool get showHidden => _showHidden;
  bool get transferring => _batch != null;
  double get transferProgress => _batch?.progress ?? 0;

  /// Null for a transfer of one file too, which the file manager shows on the
  /// file's own row.
  String? get transferLabel => _batch?.label;
  bool get transferIsUpload => _batch?.upload ?? false;
  bool get cancelRequested => _batch?.cancelled ?? false;

  /// Whether the Flipper actually stopped the transfer that threw [e]. False
  /// when it went on sending past [_cancelAcknowledgement]: the transfer is
  /// then dropped from the screen without a word, since the firmware will
  /// finish it regardless and "cancelled" would be a lie. Asked of the
  /// exception rather than kept in a field, because transfers run side by
  /// side and each ends in its own cancel.
  bool cancelAcknowledged(FlipperCancelledException e) =>
      _unacknowledged[e] != true;

  /// Whether [entries] may be downloaded now: always when each is a file of
  /// one frame, otherwise only while no other download is running. There is
  /// no queue - what cannot start now does not start.
  bool canDownload(Iterable<RemoteEntry> entries) =>
      !_downloading || !_large(entries);

  bool _large(Iterable<RemoteEntry> entries) =>
      entries.any((e) => e.isDir || e.size > _oneFrame);

  void cancelTransfer() => _cancel(_batch);

  void cancelEntry(String path) => _cancel(_onEntry(path));

  bool entryCancelling(String path) => _onEntry(path)?.cancelled ?? false;

  /// Inline transfer progress (0..1) for the entry at [path] while a transfer
  /// is working on it, or null when idle.
  double? entryProgress(String path) => _onEntry(path)?.busyProgress;

  void _cancel(_Transfer? transfer) {
    if (transfer == null || transfer.cancelled) return;
    transfer.stopped.complete();
    _notify();
  }

  _Transfer? _onEntry(String path) {
    for (final t in _active) {
      if (t.busy == path) return t;
    }
    return null;
  }

  FileSortMode get sortMode => _sortMode;
  bool get sortAscending => _sortAscending;
  FileViewMode get viewMode => _viewMode;
  bool get isSearching => _search.trim().isNotEmpty;

  /// The storage root (`/ext`, `/int`, …) that the current path lives under.
  String get _storageRoot {
    final trimmed = _path.startsWith('/') ? _path.substring(1) : _path;
    final slash = trimmed.indexOf('/');
    final first = slash < 0 ? trimmed : trimmed.substring(0, slash);
    return first.isEmpty ? '/' : '/$first';
  }

  int _compare(RemoteEntry a, RemoteEntry b) {
    final dir = _sortAscending ? 1 : -1;
    switch (_sortMode) {
      case FileSortMode.size:
        final c = a.size.compareTo(b.size);
        return (c != 0
                ? c
                : a.name.toLowerCase().compareTo(b.name.toLowerCase())) *
            dir;
      case FileSortMode.type:
        final c = a.extension.compareTo(b.extension);
        return (c != 0
                ? c
                : a.name.toLowerCase().compareTo(b.name.toLowerCase())) *
            dir;
      case FileSortMode.name:
        return a.name.toLowerCase().compareTo(b.name.toLowerCase()) * dir;
    }
  }

  List<RemoteEntry> _filtered(bool Function(RemoteEntry) test) {
    final q = _search.trim().toLowerCase();
    final listed = listedPaths;
    final all = [
      ..._entries,
      for (final t in _active)
        if (t.dir == _path)
          ...t.pending.values.where((e) => !listed.contains(e.path)),
    ];
    final list = all.where((e) {
      if (!_showHidden && e.isHidden) return false;
      if (q.isNotEmpty && !e.name.toLowerCase().contains(q)) return false;
      return test(e);
    }).toList()..sort(_compare);
    return list;
  }

  /// Directories in the current folder, filtered + sorted.
  List<RemoteEntry> get _folders => _filtered((e) => e.isDir);

  /// Files in the current folder, filtered + sorted.
  List<RemoteEntry> get _files => _filtered((e) => !e.isDir);

  /// Folders followed by files.
  List<RemoteEntry> get entries => [..._folders, ..._files];

  /// What the last listing had, with what [entries] leaves out because it is
  /// hidden or searched past.
  Set<String> get listedPaths => {for (final e in _entries) e.path};

  bool get canGoUp => _path.length > 1 && _path != '/';

  void setSortMode(FileSortMode mode) {
    if (_sortMode == mode) {
      _sortAscending = !_sortAscending;
    } else {
      _sortMode = mode;
      _sortAscending = true;
    }
    _notify();
  }

  void toggleViewMode() {
    _viewMode = _viewMode == FileViewMode.list
        ? FileViewMode.grid
        : FileViewMode.list;
    _notify();
  }

  void setSearch(String value) {
    if (_search == value) return;
    _search = value;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void toggleHidden() {
    _showHidden = !_showHidden;
    _notify();
  }

  Future<void> open(String newPath) async {
    final path = _normalize(newPath);
    // The second tap of a double click shares the first one's listing.
    final now = path == _path ? _listingNow[path] : null;
    _path = path;
    await (now ?? refresh());
  }

  Future<void> goUp() async {
    if (!canGoUp) return;
    final idx = _path.lastIndexOf('/');
    final parent = idx <= 0 ? '/' : _path.substring(0, idx);
    await open(parent);
  }

  /// Where [name] would be in [folder]. For an entry that was listed use its
  /// [RemoteEntry.path].
  String childPath(String name, {required String folder}) =>
      _join(folder, name);

  String _join(String dir, String name) =>
      dir.endsWith('/') ? '$dir$name' : '$dir/$name';

  String _relative(String dir, String remotePath) {
    final prefix = _join(dir, '');
    return remotePath.startsWith(prefix)
        ? remotePath.substring(prefix.length)
        : basename(remotePath);
  }

  /// Runs [body] as one task, bound to the Flipper it starts against.
  ///
  /// Every browse and transfer here is several device calls with waits between
  /// them - list, then read, then write, then list again - and the file tree
  /// they describe belongs to one Flipper. Bound, a copy that spans a device
  /// switch finishes where it began; unbound, its second half would be read
  /// from one Flipper and written to another.
  ///
  /// Not on the single-call operations. One request cannot be split across two
  /// devices: the session is resolved once, when it is sent. The page runs
  /// several of them inside one call of this to delete a selection.
  Future<T> onOneFlipper<T>(Future<T> Function() body) =>
      _client.runTask(FlipperRequestPriority.background, body);

  /// Runs one transfer. Queued transfers wait for each other and own the
  /// progress bar; an unqueued one - a file opened or shared - runs alongside
  /// and shows only on its own row, so a long batch never blocks a tap.
  Future<T> _transfer<T>({
    required String dir,
    required bool upload,
    required bool batch,
    bool queued = true,
    required Future<T> Function(_Transfer t) body,
  }) {
    Future<T> run() => onOneFlipper(() async {
      final t = _Transfer(
        dir: dir,
        upload: upload,
        label: batch ? l10n.fmPreparingTransfer : null,
      );
      _active.add(t);
      if (queued) _batch = t;
      _notify();
      try {
        return await _client.activity.run(
          FlipperWork.fileTransfer,
          () => body(t),
        );
      } finally {
        _active.remove(t);
        if (identical(_batch, t)) _batch = null;
        _notify();
      }
    });
    if (!queued) return run();
    final previous = _transfers;
    final released = Completer<void>();
    _transfers = released.future;
    // Bound before the wait: another Flipper may be in use once it is over.
    return onOneFlipper(() => previous.then((_) => run()))
        .whenComplete(released.complete);
  }

  /// Runs [download], and while it lasts refuses every other one that is
  /// [large] - the page asks [canDownload] first, so this only ever meets a
  /// second one by mistake.
  Future<T> _download<T>(bool large, Future<T> Function() download) {
    if (!large) return download();
    if (_downloading) throw StateError('A download is already running');
    _downloading = true;
    _notify();
    return download().whenComplete(() {
      _downloading = false;
      _notify();
    });
  }

  void _throwIfCancelled(_Transfer t, String path) {
    if (!t.cancelled) return;
    throw t.upload
        ? FlipperWriteCancelledException(path)
        : FlipperReadCancelledException(path);
  }

  /// Shows [t] at work on [item]. What is sent to the Flipper gets a row to
  /// stand for it until it is listed. What is downloaded is listed already.
  void _track(_Transfer t, String item, {required bool isDir, int size = 0}) {
    final path = t.busy = _join(t.dir, item);
    if (t.upload) {
      t.pending[item] = RemoteEntry(
        path: path,
        size: size,
        isDir: isDir,
        pending: true,
      );
    }
    _notify();
  }

  /// Whether [job]'s file is in the folder of [t] itself, and not in a folder
  /// there.
  bool _isItem(_Transfer t, _Job job) =>
      _relative(t.dir, job.remote) == job.item;

  /// Gives every one of [jobs] a path of its own. The first file of a name
  /// keeps it, and each after it gets the next number that is free among [jobs]
  /// and [dirs]: `gate (2).sub`. A folder keeps its name, so a file that has it
  /// too gets a number, first or not. To the card `a` and `A` are one name.
  ///
  /// What is on the Flipper is asked about instead. With a number past it, the
  /// same files sent once more would be there twice. #861
  void _keepApart(_Transfer t, List<String> dirs, List<_Job> jobs) {
    final taken = {for (final d in dirs) d.toLowerCase()};
    final repeated = [
      for (final job in jobs)
        if (!taken.add(job.remote.toLowerCase())) job,
    ];
    for (final job in repeated) {
      final folder = dirname(job.remote);
      final name = numberedName(
        basename(job.remote),
        (name) => taken.contains(_join(folder, name).toLowerCase()),
      );
      if (_isItem(t, job)) job.item = name;
      job.remote = _join(folder, name);
      taken.add(job.remote.toLowerCase());
    }
  }

  void _transferFailed(String what, String path, Object e) {
    _error = _lastFailure = '$e';
    LogService.warn('[FileManager] $what $path failed: $e');
    _notify();
  }

  Future<_Outcome> _runJobs(
    _Transfer t,
    List<_Job> jobs, {
    required String Function(String name, int index, int total) label,
    ConflictResolver? resolve,
    Set<String> unmade = const {},
  }) async {
    final outcome = _Outcome();
    final skipped = <_Job>{};
    final renamed = <_Job, String>{};
    final unlessSame = <_Job>{};
    final conflicts = jobs.where((job) => job.existingSize != null).toList();
    if (conflicts.isNotEmpty) {
      // The names taken in each folder, one set for all the conflicts in it.
      final names = <String, Set<String>>{};
      String folder(_Job job) => dirname(job.remote).toLowerCase();
      for (final job in jobs) {
        (names[folder(job)] ??= {
          for (final name in job.existing?.keys ?? const <String>[])
            name.toLowerCase(),
        }).add(basename(job.remote).toLowerCase());
      }
      final answer = await resolve?.call(t.dir, jobs.length, [
        for (final c in conflicts)
          FileConflict(
            name: _relative(t.dir, c.remote),
            size: c.size,
            existingSize: c.existingSize!,
            siblings: names[folder(c)]!,
          ),
      ]);
      for (var i = 0; i < conflicts.length; i++) {
        final choice = answer?.choices[i] ?? const ConflictChoice.skip();
        switch (choice.action) {
          case ConflictAction.skip:
            skipped.add(conflicts[i]);
          case ConflictAction.replace:
            if (answer!.skipIdentical) unlessSame.add(conflicts[i]);
          case ConflictAction.rename:
            renamed[conflicts[i]] = _join(
              dirname(conflicts[i].remote),
              choice.newName!,
            );
        }
      }
    }

    final progress = _BatchProgress(jobs);
    final throttle = ProgressThrottle();
    void publish() {
      t.progress = progress.overall;
      t.busyProgress = progress.item;
      if (throttle.shouldEmit(t.progress)) _notify();
    }

    if (jobs.length <= 1) t.label = null;
    Future<void> runAll() async {
      for (var i = 0; i < jobs.length; i++) {
        final job = jobs[i];
        _throwIfCancelled(t, job.remote);
        progress.start(job);
        // Not left out of [jobs] by the caller, so that the trace counts it.
        if (unmade.contains(dirname(job.remote))) {
          outcome.fail(job);
          progress.finish();
          publish();
          continue;
        }
        final identical = unlessSame.contains(job) && await _sameContent(job);
        if (skipped.contains(job) || (identical && job.finish == null)) {
          outcome.skip(job);
          if (identical) outcome.doneItems.add(job.item);
          progress.finish();
          publish();
          continue;
        }
        final target = renamed[job] ?? job.remote;
        final isItem = _isItem(t, job);
        final row = isItem ? basename(target) : job.item;
        if (jobs.length > 1) {
          t.label = label(basename(target), i + 1, jobs.length);
        }
        t.busyProgress = progress.item;
        if (row != job.item) t.pending.remove(job.item);
        _track(t, row, isDir: !isItem, size: progress.itemTotal);
        // A read or a write the link dropped under has already waited for its
        // Flipper inside flipperlib, up to the reconnect's own deadline, and
        // been tried again - once - when it was back; a move's delete does the
        // same in [_deleteMoved]. Nothing here waits or retries.
        final there =
            identical ||
            await job.run(target, (p) {
              progress.file = p;
              publish();
            });
        final ok = there && (await job.finish?.call() ?? true);
        if (ok) {
          outcome.doneItems.add(job.item);
        } else {
          // Cancelled while it failed is cancelled, even on the last file,
          // which has no file after it to notice. Which failures of a
          // cancelled read or write flipperlib already reports as a cancel is
          // in `storageReadChunked` and `storageWriteChunked`; a local save or
          // a move's delete is the batch's own.
          _throwIfCancelled(t, job.remote);
          outcome.fail(job);
        }
        progress.finish();
        publish();
        // A failure with the Flipper gone ends the batch: every file after it
        // would fail the same way. Before #615 each upload also waited thirty
        // seconds first for a reconnect that was not coming - hours for a
        // folder, under a progress bar that kept moving.
        if (!ok && _boundFlipperGone()) {
          final rest = jobs.skip(i + 1).toList();
          for (final left in rest) {
            if (skipped.contains(left)) {
              outcome.skip(left);
            } else {
              outcome.fail(left);
            }
          }
          if (rest.isNotEmpty) {
            LogService.caught(
              '[FileManager] batch stopped after ${job.remote}: the Flipper '
              'is gone, ${rest.length} not tried',
            );
          }
          _becauseGone();
          return;
        }
      }
    }

    // Only a write is traced file by file, so only a batch of writes needs
    // gathering under one transaction. `t.upload` is every transfer that
    // writes to the Flipper - an upload, a copy or a move.
    if (jobs.length > 1 && t.upload) {
      await _traceBatch(jobs, outcome, runAll);
    } else {
      await runAll();
    }
    return outcome;
  }

  /// Times a batch of writes as one `file.batch` transaction, so each file's
  /// `file.transfer` arrives as a child span rather than a transaction of its
  /// own. One transaction a file was about eight envelopes a second for a
  /// folder of small files, and on Android, iOS and macOS the native SDK keeps
  /// at most `maxCacheItems` on disk, deleting the oldest when more arrive than
  /// it can send - an error report among them included. #636.
  ///
  /// **The totals are noted here** because the SDK creates only the first
  /// `maxSpans` spans of a transaction, of any kind, and a no-op for the rest -
  /// so a large folder cannot be counted from its spans, and the `restarts` of
  /// a file past that limit go nowhere. On a cancel, the file it landed on and
  /// every file after it are in neither `failed` nor `skipped`.
  Future<void> _traceBatch(
    List<_Job> jobs,
    _Outcome outcome,
    Future<void> Function() runAll,
  ) => traced('file.batch', (trace) async {
    trace.note('files', jobs.length);
    trace.note('bytes', jobs.fold<int>(0, (sum, job) => sum + job.size));
    try {
      await runAll();
    } on FlipperCancelledException {
      trace.cancelled();
      rethrow;
    } finally {
      trace.note('failed', outcome.failed.length);
      trace.note('skipped', outcome.skipped.length);
    }
    if (outcome.failed.isNotEmpty) {
      trace.failed(_boundFlipperGone() ? 'flipper gone' : 'files failed');
    }
  });

  /// The Flipper this transfer is bound to is gone: not connected, and not
  /// on its way back.
  ///
  /// Gone, not merely down. A binding is not alive for the whole of an
  /// automatic reconnect either, and a batch that stopped there would count
  /// every file after a BLE drop as failed while the Flipper came back a
  /// second later. On its way back is bounded by the reconnect's deadline,
  /// about ninety seconds from the fault; `FlipperClient.reconnectTimeout`
  /// says what can outlast it.
  ///
  /// Asked of the binding, not `isConnected`: a transfer runs as a task bound
  /// to the Flipper it started on, and the active one may be another.
  bool _boundFlipperGone() {
    final flipper = _client.bindCurrentSession();
    return !flipper.isAlive && !flipper.isConnecting;
  }

  /// Gives [_boundFlipperGone] as the reason, in place of the error of the dead
  /// link.
  void _becauseGone() {
    _error = _lastFailure = l10n.fmTransferDeviceGone;
    _notify();
  }

  Future<bool> _sameContent(_Job job) async {
    final source = await job.sourceMd5?.call();
    if (source == null) return false;
    final existing = await _remoteMd5(job.remote);
    return existing != null && existing == source.toLowerCase();
  }

  Future<String?> _remoteMd5(String remotePath) async {
    try {
      final batch = await _client.storageMd5sum(
        Md5sumRequest(path: remotePath),
        timeout: const Duration(seconds: 15),
      );
      final sum = batch.items.isEmpty
          ? ''
          : batch.items.first.md5sum.trim().toLowerCase();
      return sum.isEmpty ? null : sum;
    } catch (e) {
      LogService.warn('[FileManager] md5 $remotePath failed: $e');
      return null;
    }
  }

  /// What the Flipper answers to [request], which is about [path]. A cancel of
  /// [t] ends the wait for it.
  ///
  /// Asked again for as long as its time runs out before it is sent. Another
  /// transfer can be running beside this one, started before Files was opened
  /// again, and a file it uploads holds the link until all of it is sent:
  /// minutes, over Bluetooth. That says nothing about [path]. #766
  ///
  /// Asked once more when no answer comes, and once more when the link drops and
  /// is back, so [request] has to be safe to repeat: it may have been carried out
  /// before its answer was lost. A refusal is an answer.
  ///
  /// What was asked cannot be taken back, and may still be sent after a cancel:
  /// a cancelled upload can leave an empty folder.
  Future<T> _ask<T>(
    _Transfer t,
    String path,
    Future<T> Function() request,
  ) async {
    for (var unanswered = false, dropped = false; ;) {
      try {
        late final T answer;
        await Future.any<void>([
          request().then((a) => answer = a),
          t.stopped.future,
        ]);
        _throwIfCancelled(t, path);
        return answer;
      } on FlipperUnsentTimeoutException {
        continue;
      } on TimeoutException {
        if (unanswered) rethrow;
        unanswered = true;
      } catch (e) {
        if (dropped || !_client.isLinkDropError(e) || !await _flipperBack(t)) {
          rethrow;
        }
        dropped = true;
      }
    }
  }

  /// The files and folders in [remoteDir], for [t] to work through. Throws
  /// [_LeftOut] when the Flipper does not say.
  Future<List<File>> _filesIn(_Transfer t, String remoteDir) async {
    try {
      final batch = await _ask(
        t,
        remoteDir,
        () => _client.storageList(
          ListRequest(path: remoteDir),
          timeout: const Duration(seconds: 30),
        ),
      );
      return [for (final r in batch.items) ...r.file];
    } catch (e) {
      _throwIfCancelled(t, remoteDir);
      _transferFailed('list', remoteDir, e);
      if (_boundFlipperGone()) _becauseGone();
      throw const _LeftOut();
    }
  }

  /// What [remoteDir] holds, to ask about the files [t] would replace.
  ///
  /// Throws as [_filesIn] does. If a folder that could not be read passed for
  /// an empty one, its files would be replaced without a question. #725
  Future<_Listing> _listing(_Transfer t, String remoteDir) async =>
      LinkedHashMap(
        equals: (a, b) => a.toLowerCase() == b.toLowerCase(),
        hashCode: (name) => name.toLowerCase().hashCode,
      )..addAll({
        for (final f in await _filesIn(t, remoteDir))
          f.name: (isDir: f.type == File_FileType.DIR, size: f.size),
      });

  /// The listing of [remoteDir], so files under it can be checked for
  /// conflicts, or null when it is not there yet. [beside] lists the folder it
  /// is in, and is null when that is not there either.
  ///
  /// Throws [_LeftOut] when it cannot be read, or when a file has its name.
  Future<_Listing?> _existingDir(
    _Transfer t,
    _Listing? beside,
    String remoteDir,
  ) async {
    final there = beside?[basename(remoteDir)];
    if (there == null) return null;
    if (there.isDir) {
      t.there.add(remoteDir);
      return _listing(t, remoteDir);
    }
    _transferFailed('mkdir', remoteDir, l10n.fmConflictRenameTaken);
    throw const _LeftOut();
  }

  Future<List<int>?> _read(
    _Transfer t,
    String remotePath,
    int expectedSize,
    void Function(double progress) onProgress,
  ) async {
    try {
      return await _client.storageReadChunked(
        remotePath,
        expectedSize: expectedSize,
        onProgress: onProgress,
        isCancelled: () => t.cancelled,
      );
    } on FlipperReadCancelledException catch (e) {
      final drained = await e.drained
          .then((_) => true)
          .timeout(_cancelAcknowledgement, onTimeout: () => false);
      if (!drained) _unacknowledged[e] = true;
      rethrow;
    } catch (e) {
      _transferFailed('read', remotePath, e);
      return null;
    }
  }

  /// Timed as one operation — ADR 0013 §2 names file transfer, and names
  /// counting the restarts with it.
  ///
  /// Here rather than on `writeBytes`, because every write in the batching
  /// architecture comes through this one method - a single upload, the write
  /// half of a copy, and each file of a move. One wrap covers all three, where
  /// the earlier placement on `writeBytes` covered only the first. In a batch
  /// of more than one file it is a child span of [_traceBatch]'s transaction.
  ///
  /// `restarts` is the library's own count: `autoReconnect` is on, and when the
  /// link drops `client/api/storage.dart` waits for the session and starts the
  /// upload again from offset 0, once. A screen cannot tell that from its
  /// progress, which is throttled and reset between jobs.
  ///
  /// The path is noted and the scrubber earns its keep on it: `/ext/nfc/Office
  /// badge.nfc` arrives with the filename replaced, leaving the directory and
  /// the extension - which is the half worth having, since it says what kind
  /// of thing was being written and not whose card it was.
  Future<bool> _write(
    _Transfer t,
    String remotePath,
    List<int> data,
    void Function(double progress) onProgress,
  ) => traced('file.transfer', (trace) async {
    trace.note('path', remotePath);
    trace.note('bytes', data.length);
    // Which link carried it, so a failure count can be split by link rather
    // than guessed from the platform - #615 had to infer it from the connects
    // of the same releases.
    final link = _client.bindCurrentSession().device?.link;
    if (link != null) trace.note('link', link.name);
    try {
      await _client.storageWriteChunked(
        remotePath,
        data,
        onProgress: onProgress,
        onRestart: () => trace.count('restarts'),
        isCancelled: () => t.cancelled,
      );
      return true;
    } on FlipperCancelledException {
      // The user's own decision rather than a fault, so `cancelled`, which
      // `traced` keeps through the rethrow. The field stays too: earlier
      // releases sent a cancelled write as `internal_error` with only this
      // field to tell it apart, and one query on it covers both.
      trace.cancelled();
      trace.note('cancelled', true);
      rethrow;
    } catch (e) {
      // `trace.failed()` because this catches and answers `false`; without it
      // a refused write would arrive as a successful transfer.
      trace.failed('$e');
      _transferFailed('write', remotePath, e);
      return false;
    }
  });

  Future<String?> _saveLocal(
    String remotePath,
    List<int> bytes,
    Future<String> Function() localPath,
  ) async {
    try {
      final file = io.File(await localPath());
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes, flush: true);
      return file.path;
    } catch (e) {
      // The half after the device: a folder that cannot be made or a disk
      // with no room threw out of here into callers with no catch, so opening
      // a file in the editor on a full phone produced an unlabelled
      // [uncaught] and an editor that never opened. #110.
      _transferFailed('save', remotePath, e);
      return null;
    }
  }

  /// Makes the folder [remotePath] for [t], and answers whether it is there
  /// now.
  Future<bool> _ensureDir(_Transfer t, String remotePath) async {
    try {
      await _ask(
        t,
        remotePath,
        () => _client.storageMkdir(
          MkdirRequest(path: remotePath),
          timeout: const Duration(seconds: 15),
        ),
      );
      return true;
    } on FlipperRpcStorageExistException {
      return true;
    } catch (e) {
      _throwIfCancelled(t, remotePath);
      _transferFailed('mkdir', remotePath, e);
      if (_boundFlipperGone()) _becauseGone();
      return false;
    }
  }

  /// Makes those of [dirs] that are not there yet, each listed after the folder
  /// it is in, and answers which could not be made.
  ///
  /// Nothing below one of those is asked for: the Flipper would answer that the
  /// path does not exist, in place of the reason. Nor is anything once the
  /// Flipper is gone. #766
  Future<Set<String>> _makeDirs(_Transfer t, Iterable<String> dirs) async {
    final unmade = <String>{};
    var gone = false;
    for (final d in dirs.toSet().difference(t.there)) {
      _throwIfCancelled(t, d);
      if (gone || unmade.contains(dirname(d))) {
        unmade.add(d);
      } else if (!await _ensureDir(t, d)) {
        unmade.add(d);
        gone = _boundFlipperGone();
      }
    }
    return unmade;
  }

  Future<void> refresh() => onOneFlipper(_refresh);

  /// Per folder: the listing that is out, and the one promised to callers who
  /// arrived while it was.
  ///
  /// Nothing *in the controller* read `_loading`, so the toolbar's own gate was
  /// the only thing stopping a folder being listed twice over - and the retry
  /// buttons in both error panels pass `refresh` straight through, as does
  /// pull-to-refresh.
  /// Two listings of one folder overlap, and whichever lands last wins, which
  /// need not be the newer one.
  ///
  /// Coalesced rather than dropped, which is what this guard first did and what
  /// `ArchiveController._syncCategory`'s `if (_syncing) return;` can afford.
  /// Ten call sites here `await refresh()` *after changing the folder* -
  /// delete, rename, create, paste, upload - and a dropped refresh would make
  /// that await a lie: the pre-delete listing lands afterwards and the deleted
  /// file is still on screen with nothing said. So a caller who arrives while a
  /// listing is out is promised one that starts after it, and everybody who
  /// arrives in that window shares it. Two refreshes cost one extra listing,
  /// ten also cost one, and none of them overlap. A second [open] of the folder
  /// being listed shares the listing that is out.
  ///
  /// A bare flag could not do even the first job: `open()` moves `_path` and
  /// then calls this, so it would skip the new folder's listing altogether and
  /// leave the previous folder's entries on screen under the new path.
  ///
  /// Listings of two *different* paths still overlap - that is tapping two
  /// folders quickly rather than one twice - but the one that lands for a
  /// folder the user has left now writes nothing, which is the half of that
  /// race that reached the screen. #244.
  final Map<String, Future<void>> _listingNow = {};
  final Map<String, Future<void>> _listingNext = {};

  Future<void> _refresh() {
    final path = _path;
    final now = _listingNow[path];
    if (now == null) return _listOnce(path);
    return _listingNext[path] ??= now.then((_) {
      // Dropped before the next listing starts, so callers arriving during
      // *that* one are promised a further listing rather than this one.
      _listingNext.remove(path);
      // The one listing here that is still free to drop. Closing the page
      // between the first landing and this starting otherwise sent a
      // 30-second request to the device for a result nobody would read -
      // `_disposed` gates `_notify` only.
      //
      // Not an `async` callback, which is what this was: inside one, the
      // `remove` above becomes a dropped future the analyzer asks to be
      // `unawaited`, and that is the keyword this repository's budget test
      // counts. A sync callback returning the future keeps both quiet.
      if (_disposed) return Future<void>.value();
      return _listOnce(path);
    });
  }

  Future<void> _listOnce(String path) {
    // Registered before it is returned, and before `_list` can suspend: the
    // whole point is that the next caller in this microtask sees it.
    //
    // The braces are load-bearing. `whenComplete` awaits a future its callback
    // returns, and `Map.remove` answers with the value it removed - which here
    // is this very future, so the arrow form deadlocked on itself and every
    // listing hung for ever.
    final work = _list(path).whenComplete(() {
      _listingNow.remove(path);
    });
    _listingNow[path] = work;
    return work;
  }

  Future<void> _list(String path) async {
    // Internal storage (`/int`) holds mostly dot-prefixed system files, so
    // reveal hidden entries automatically when first entering that root. The
    // user can still toggle them off afterwards.
    final root = _storageRoot;
    if (root != _lastRoot) {
      _lastRoot = root;
      if (root == '/int') _showHidden = true;
    }
    _loading = true;
    _error = null;
    _notify();
    try {
      final batch = await _client.storageList(
        ListRequest(path: path),
        timeout: const Duration(seconds: 30),
      );
      final out = <RemoteEntry>[];
      for (final r in batch.items) {
        for (final f in r.file) {
          out.add(
            RemoteEntry(
              path: _join(path, f.name),
              size: f.size,
              isDir: f.type == File_FileType.DIR,
            ),
          );
        }
      }
      // Nothing, if the user has moved on. A listing is answered for the path
      // it asked about, and `_path` can have moved while it was out; writing
      // it anyway puts one folder's entries on screen under another's name and
      // clears the spinner of the listing still running. Cheaper and more
      // general than keeping the two paths from overlapping in the first
      // place.
      if (path != _path) return;
      _entries = out;
    } catch (e) {
      // Not _lastFailure: that one belongs to something the user asked for,
      // and the panel below already renders this one for as long as the
      // listing it describes is on screen.
      LogService.caught('[FileManager] list $path failed: $e');
      if (path != _path) return;
      _error = '$e';
      _entries = const [];
    } finally {
      // Only for the listing that still describes what is on screen - and the
      // early returns above skip the finally's body the same way, which is why
      // this check is here rather than around the writes alone.
      if (path == _path) {
        _loading = false;
        _notify();
      }
    }
  }

  Future<List<int>?> readBytes(String remotePath) async {
    try {
      return await _client.storageReadChunked(
        remotePath,
        timeout: const Duration(minutes: 5),
      );
    } catch (e) {
      _error = _lastFailure = '$e';
      LogService.caught('[FileManager] read $remotePath failed: $e');
      _notify();
      return null;
    }
  }

  Future<bool> writeBytes(String remotePath, List<int> data) => _transfer(
    dir: dirname(remotePath),
    upload: true,
    batch: false,
    body: (t) => _writeOne(t, remotePath, data),
  );

  Future<bool> _writeOne(_Transfer t, String remotePath, List<int> data) async {
    final name = basename(remotePath);
    final outcome = await _runJobs(t, [
      _Job(
        item: name,
        remote: remotePath,
        size: data.length,
        run: (target, onProgress) => _write(t, target, data, onProgress),
      ),
    ], label: l10n.fmUploadingOf);
    return outcome.failed.isEmpty;
  }

  /// Makes an empty file in the folder [into]: `new.txt`, or `new1.txt` and so
  /// on when that is taken. Returns its path, or null when it could not be made.
  ///
  /// The Flipper is asked what is taken. [entries] cannot tell: they leave out
  /// what is hidden or searched past, and are still the old folder's while
  /// another one is being opened. A write to a name that is taken empties that
  /// file. #718
  Future<String?> createFile({required String into}) => _transfer(
    dir: into,
    upload: true,
    batch: false,
    body: (t) async {
      var path = _join(into, 'new.txt');
      try {
        for (var i = 1; await existsOnFlipper(_client, path); i++) {
          path = _join(into, 'new$i.txt');
        }
      } catch (e) {
        _transferFailed('stat', path, e);
        return null;
      }
      return await _writeOne(t, path, const []) ? path : null;
    },
  );

  Future<bool> delete(String remotePath, {bool recursive = false}) async {
    try {
      await _sendDelete(remotePath, recursive: recursive);
      return true;
    } catch (e) {
      return _deleteFailed(remotePath, e);
    }
  }

  Future<void> _sendDelete(String remotePath, {bool recursive = false}) =>
      _client.storageDelete(
        DeleteRequest(path: remotePath, recursive: recursive),
        timeout: const Duration(seconds: 60),
      );

  /// Records why a delete of [remotePath] failed, and answers false.
  bool _deleteFailed(String remotePath, Object e) {
    _error = _lastFailure = '$e';
    LogService.caught('[FileManager] delete $remotePath failed: $e');
    _notify();
    return false;
  }

  Future<bool> mkdir(String remotePath) async {
    try {
      await _client.storageMkdir(
        MkdirRequest(path: remotePath),
        timeout: const Duration(seconds: 15),
      );
      return true;
    } catch (e) {
      _error = _lastFailure = '$e';
      LogService.caught('[FileManager] mkdir $remotePath failed: $e');
      _notify();
      return false;
    }
  }

  Future<bool> launchFap(String remotePath) async {
    try {
      await _client.appStart(
        StartRequest(name: remotePath, args: ''),
        timeout: const Duration(seconds: 15),
      );
      return true;
    } on FlipperRpcAppSystemLockedException {
      rethrow;
    } on FlipperRpcBusyException {
      rethrow;
    } catch (e) {
      _error = _lastFailure = '$e';
      LogService.caught('[FileManager] appStart $remotePath failed: $e');
      _notify();
      return false;
    }
  }

  /// The message for why [source] is not copied or moved into [into] at all, or
  /// null when nothing stops it. A file with its name does not: the user is
  /// asked about that one.
  String? _refusal(RemoteEntry source, String into, {required bool move}) {
    final from = devicePathKey(source.path);
    // It would be written onto itself, and deleted after that by a move.
    if (devicePathKey(_join(into, source.name)) == from) {
      return l10n.fmConflictRenameTaken;
    }
    // The source goes last, and would take the copy inside it along.
    if (move && '${devicePathKey(into)}/'.startsWith('$from/')) {
      return l10n.fmMoveIntoItself;
    }
    return null;
  }

  /// Moves [sources] into the folder [into]. Takes and returns what [copyInto]
  /// does.
  ///
  /// The Flipper renames what it can. The rest goes to [copyInto]: what the
  /// Flipper did not rename, what meets a taken name, which is asked about
  /// there, and what [_refusal] stops, which is counted there as failed.
  Future<({int failed, int skipped})> moveInto(
    List<RemoteEntry> sources, {
    required String into,
    ConflictResolver? resolve,
  }) => onOneFlipper(() async {
    final rest = <RemoteEntry>[];
    for (final source in sources) {
      if (_refusal(source, into, move: true) != null ||
          !await rename(source.path, _join(into, source.name))) {
        rest.add(source);
      }
    }
    if (rest.isEmpty) return (failed: 0, skipped: 0);
    return copyInto(rest, into: into, move: true, resolve: resolve);
  });

  /// Copies [sources] - files and whole folders, all of one directory of the
  /// Flipper - into its folder [into], deleting each source afterwards when
  /// [move].
  ///
  /// Returns how many sources did not arrive whole or, with [move], could not be
  /// deleted afterwards, and how many the user skipped, with nothing copied.
  Future<({int failed, int skipped})> copyInto(
    List<RemoteEntry> sources, {
    required String into,
    required bool move,
    ConflictResolver? resolve,
  }) {
    return _transfer(
      dir: into,
      upload: true,
      batch: sources.length > 1,
      body: (t) async {
        final left = <String>{};
        for (final source in sources) {
          final refusal = _refusal(source, into, move: move);
          if (refusal == null) continue;
          _lastFailure = refusal;
          left.add(source.name);
        }
        if (left.length == sources.length) {
          return (failed: left.length, skipped: 0);
        }
        if (sources case [final only]) {
          _track(t, only.name, isDir: only.isDir, size: only.size);
        }
        final _Listing here;
        try {
          here = await _listing(t, into);
        } on _LeftOut {
          return (failed: sources.length, skipped: 0);
        }
        final dirs = <String, List<String>>{};
        final jobs = <_Job>[];
        for (final source in sources) {
          _throwIfCancelled(t, source.path);
          final name = source.name;
          if (left.contains(name)) continue;
          final dest = _join(into, name);
          if (!source.isDir) {
            jobs.add(
              _copyJob(t, source.path, dest, source.size, name, here, move),
            );
            continue;
          }
          final itemDirs = <String>[];
          final itemJobs = <_Job>[];
          try {
            await _planCopy(
              t,
              source.path,
              dest,
              itemDirs,
              itemJobs,
              name,
              here,
              move,
            );
          } on _LeftOut {
            left.add(name);
            continue;
          }
          dirs[name] = itemDirs;
          jobs.addAll(itemJobs);
        }
        final unmade = await _makeDirs(t, dirs.values.expand((d) => d));
        for (final MapEntry(key: name, value: itemDirs) in dirs.entries) {
          // An empty folder has no file to fail in its place.
          if (itemDirs.any(unmade.contains)) left.add(name);
        }
        final outcome = await _runJobs(
          t,
          jobs,
          label: l10n.fmCopyingOf,
          resolve: resolve,
          unmade: unmade,
        );
        final failed = {...left, ...outcome.failedItems};
        for (final source in sources) {
          final name = source.name;
          final itemDirs = dirs[name];
          if (!move ||
              itemDirs == null ||
              failed.contains(name) ||
              outcome.skippedItems.contains(name)) {
            continue;
          }
          // Copied, but the Flipper went before its source could go: the move
          // did not finish, and a delete now would fail on the dead link.
          if (_boundFlipperGone()) {
            _becauseGone();
            failed.add(name);
          } else if (!await _deleteEmptied(t, [
            for (final d in itemDirs)
              '${source.path}${d.substring(_join(into, name).length)}',
          ])) {
            failed.add(name);
          }
        }
        return (
          failed: failed.length,
          skipped: outcome.skippedItems.difference(outcome.doneItems).length,
        );
      },
    );
  }

  /// Deletes [folders], whose files [t] has moved out. The last one goes first:
  /// a folder is listed before those in it.
  ///
  /// One by one, because the Flipper refuses to delete a folder that still
  /// holds something. That is a file it does not list, or one the move itself
  /// put there: `/ext/a/a/a` goes into `/ext/a/a` when `/ext/a/a` is moved to
  /// `/ext`.
  Future<bool> _deleteEmptied(_Transfer t, List<String> folders) async {
    for (final folder in folders.reversed) {
      _throwIfCancelled(t, folder);
      if (!await _deleteMoved(t, folder)) {
        _throwIfCancelled(t, folder);
        return false;
      }
    }
    return true;
  }

  /// [beside] is as for [_existingDir].
  Future<void> _planCopy(
    _Transfer t,
    String fromDir,
    String toDir,
    List<String> dirs,
    List<_Job> jobs,
    String item,
    _Listing? beside,
    bool move,
  ) async {
    dirs.add(toDir);
    final existing = await _existingDir(t, beside, toDir);
    for (final f in await _filesIn(t, fromDir)) {
      _throwIfCancelled(t, fromDir);
      final from = _join(fromDir, f.name);
      final to = _join(toDir, f.name);
      if (f.type == File_FileType.DIR) {
        await _planCopy(t, from, to, dirs, jobs, item, existing, move);
      } else {
        jobs.add(_copyJob(t, from, to, f.size, item, existing, move));
      }
    }
  }

  _Job _copyJob(
    _Transfer t,
    String from,
    String to,
    int size,
    String item,
    _Listing? existing,
    bool move,
  ) => _Job(
    item: item,
    remote: to,
    size: size,
    existing: existing,
    sourceMd5: () => _remoteMd5(from),
    run: (target, onProgress) async {
      final bytes = await _read(t, from, size, (p) => onProgress(p / 2));
      return bytes != null &&
          await _write(t, target, bytes, (p) => onProgress(0.5 + p / 2));
    },
    finish: move ? () => _deleteMoved(t, from) : null,
  );

  /// Deletes the source of a file [t] has just moved, or a folder it has
  /// emptied, asking once more after a link drop.
  ///
  /// The read and the write before it wait out a reconnect inside flipperlib
  /// and go on, but `storageDelete` has no restart of its own. A drop during
  /// it failed the move with the copy already at its destination and the
  /// source still in place, and the next try met a conflict. So it waits for
  /// its Flipper as they do - up to the reconnect's own deadline, or until
  /// [t] is cancelled - and asks once more. The first request may have
  /// landed before its answer was lost, so a source already gone is deleted.
  Future<bool> _deleteMoved(_Transfer t, String from) async {
    try {
      await _sendDelete(from);
      return true;
    } catch (e) {
      if (!_client.isLinkDropError(e) || !await _flipperBack(t)) {
        // Recorded even when [t] was cancelled during the wait, which the
        // batch then throws: a move that stopped there leaves its source
        // behind, and this is the line that says which.
        return _deleteFailed(from, e);
      }
    }
    try {
      await _sendDelete(from);
      return true;
    } on FlipperRpcStorageNotExistException {
      // Gone already: the first request landed before its answer was lost.
      return true;
    } catch (e) {
      return _deleteFailed(from, e);
    }
  }

  /// Waits for the Flipper [t] is bound to - a wait inside a task follows the
  /// task's own session - for as long as its reconnect may take, or until [t]
  /// is cancelled. True when it is back.
  Future<bool> _flipperBack(_Transfer t) => Future.any([
    _client.waitForRpcSession(_client.reconnectWindow),
    t.stopped.future.then((_) => false),
  ]);

  /// Renames [oldPath] to [newPath] - a move, when that is in another folder -
  /// and answers whether it did.
  ///
  /// Not when the name is taken: the file there would be deleted. #725
  Future<bool> rename(String oldPath, String newPath) => onOneFlipper(() async {
    try {
      if (await renameIsTaken(_client, oldPath, newPath)) {
        _lastFailure = l10n.fmConflictRenameTaken;
        return false;
      }
      await _client.storageRename(
        RenameRequest(oldPath: oldPath, newPath: newPath),
        timeout: const Duration(seconds: 30),
      );
      return true;
    } catch (e) {
      _error = _lastFailure = '$e';
      LogService.caught('[FileManager] rename $oldPath failed: $e');
      _notify();
      return false;
    }
  });

  /// Reads [remotePath] for a receiver outside the app - a drag that landed
  /// elsewhere - alongside whatever else is running. Null when the read failed
  /// or [onCancel] fired first.
  Future<List<int>?> exportBytes(
    String remotePath, {
    int expectedSize = 0,
    Listenable? onCancel,
    void Function(double progress)? onProgress,
  }) async {
    try {
      return await _download(expectedSize > _oneFrame, () {
        return _transfer(
          dir: dirname(remotePath),
          upload: false,
          batch: false,
          queued: false,
          body: (t) async {
            void cancel() => _cancel(t);
            onCancel?.addListener(cancel);
            List<int>? bytes;
            try {
              await _runJobs(t, [
                _Job(
                  item: basename(remotePath),
                  remote: remotePath,
                  size: expectedSize,
                  run: (_, progress) async {
                    bytes = await _read(t, remotePath, expectedSize, (p) {
                      progress(p);
                      onProgress?.call(p);
                    });
                    return bytes != null;
                  },
                ),
              ], label: l10n.fmDownloadingOf);
            } finally {
              onCancel?.removeListener(cancel);
            }
            return bytes;
          },
        );
      });
    } on FlipperCancelledException {
      return null;
    }
  }

  /// Downloads [remotePath] into the share cache. A call for a path already
  /// on its way joins that download: both would write the one cache file, and
  /// either could read it while the other truncates it.
  Future<String?> downloadTo(String remotePath, {int expectedSize = 0}) =>
      _downloads[remotePath] ??=
          _download(expectedSize > _oneFrame, () {
            return _downloadToCache(remotePath, expectedSize);
          }).whenComplete(() {
            // A block, not an arrow: remove() hands back this very future,
            // and whenComplete would then wait on it - on itself - forever.
            _downloads.remove(remotePath);
          });

  /// The name this writes under is the name a share sheet shows: no platform
  /// the app shares on carries a filename of its own, so the receiving app
  /// reads the path's last segment. `share_remote_file.dart` says why at
  /// length; change the shared name here.
  Future<String?> _downloadToCache(String remotePath, int expectedSize) =>
      _transfer(
        dir: dirname(remotePath),
        upload: false,
        batch: false,
        queued: false,
        body: (t) async {
          String? saved;
          await _runJobs(t, [
            _Job(
              item: basename(remotePath),
              remote: remotePath,
              size: expectedSize,
              run: (_, onProgress) async {
                final bytes = await _read(
                  t,
                  remotePath,
                  expectedSize,
                  onProgress,
                );
                if (bytes == null) return false;
                saved = await _saveLocal(remotePath, bytes, () async {
                  final dir = await _defaultDownloadDir(remotePath);
                  final sep = io.Platform.pathSeparator;
                  return '$dir$sep${basename(remotePath)}';
                });
                return saved != null;
              },
            ),
          ], label: l10n.fmDownloadingOf);
          return saved;
        },
      );

  /// Downloads [entries], at least one and all of one directory, into [destDir]
  /// (files and whole directory trees, recreated recursively). A first pass
  /// enumerates the tree and sums file sizes so [transferProgress] reflects true
  /// byte-level progress across the whole batch (the read RPC streams frames,
  /// observed via [FlipperStorageApi.storageReadChunked]). Returns the number of
  /// files that failed to download, and of folders that could not be listed or
  /// made.
  Future<int> downloadEntriesTo(
    List<RemoteEntry> entries, {
    required String destDir,
  }) {
    return _download(_large(entries), () => _downloadEntries(entries, destDir));
  }

  Future<int> _downloadEntries(List<RemoteEntry> entries, String destDir) {
    return _transfer(
      dir: dirname(entries.first.path),
      upload: false,
      batch: entries.length > 1,
      queued: entries.length != 1 || entries.single.isDir,
      body: (t) async {
        final sep = io.Platform.pathSeparator;
        if (entries case [final only]) {
          _track(t, only.name, isDir: only.isDir);
        }
        final jobs = <_Job>[];
        var lostFolders = 0;
        for (final e in entries) {
          final remote = e.path;
          final local = '$destDir$sep${e.name}';
          _throwIfCancelled(t, remote);
          final plan = <(String, String, int)>[];
          if (e.isDir) {
            lostFolders += await _planDownload(t, remote, local, plan);
          } else {
            plan.add((remote, local, e.size));
          }
          for (final (from, to, size) in plan) {
            jobs.add(
              _Job(
                item: e.name,
                remote: from,
                size: size,
                run: (_, onProgress) async {
                  final bytes = await _read(t, from, size, onProgress);
                  if (bytes == null) return false;
                  return await _saveLocal(from, bytes, () async => to) != null;
                },
              ),
            );
          }
        }
        final outcome = await _runJobs(t, jobs, label: l10n.fmDownloadingOf);
        return lostFolders + outcome.failed.length;
      },
    );
  }

  /// Recursively lists [remoteDir], creating local directories (so empty
  /// folders survive) and appending every file to [out] as (remote, local, size).
  /// Returns how many folders could not be made or listed.
  Future<int> _planDownload(
    _Transfer t,
    String remoteDir,
    String localDir,
    List<(String, String, int)> out,
  ) async {
    final sep = io.Platform.pathSeparator;
    try {
      await io.Directory(localDir).create(recursive: true);
    } catch (e) {
      _throwIfCancelled(t, remoteDir);
      _transferFailed('save', remoteDir, e);
      return 1;
    }
    final List<File> files;
    try {
      files = await _filesIn(t, remoteDir);
    } on _LeftOut {
      return 1;
    }
    var lost = 0;
    for (final f in files) {
      _throwIfCancelled(t, remoteDir);
      final childRemote = _join(remoteDir, f.name);
      final childLocal = '$localDir$sep${f.name}';
      if (f.type == File_FileType.DIR) {
        lost += await _planDownload(t, childRemote, childLocal, out);
      } else {
        out.add((childRemote, childLocal, f.size));
      }
    }
    return lost;
  }

  /// What [local], a path on this computer, is called on the Flipper.
  String _nameOf(String local) =>
      nameOnCard(basename(_normalize(local.replaceAll('\\', '/'))));

  /// Uploads [localPaths] - files and whole folders from this computer - into
  /// the Flipper's folder [into]. Returns how many files were not skipped, and
  /// how many could not be written. A folder left out before its files are
  /// counted counts as one, and so does an empty folder that could not be made.
  /// With [createInto], [into] is made first when it is not there.
  Future<({int files, int failed})> uploadLocal(
    List<String> localPaths, {
    required String into,
    bool createInto = false,
    ConflictResolver? resolve,
  }) {
    return _transfer(
      dir: into,
      upload: true,
      batch: localPaths.length > 1,
      body: (t) async {
        // Its row is what shows a transfer of one item, and what cancels it, so
        // it is there before the first wait. #766
        if (localPaths case [final only]) {
          final io.FileStat(:type, :size) = await io.FileStat.stat(only);
          final isDir = type == io.FileSystemEntityType.directory;
          if (type != io.FileSystemEntityType.notFound) {
            _track(t, _nameOf(only), isDir: isDir, size: isDir ? 0 : size);
          }
        }
        if (createInto && !await _ensureDir(t, into)) {
          return (files: 0, failed: localPaths.length);
        }
        final _Listing here;
        try {
          here = await _listing(t, into);
        } on _LeftOut {
          return (files: 0, failed: localPaths.length);
        }
        final dirs = <String>[];
        final jobs = <_Job>[];
        var missing = 0;
        for (final local in localPaths) {
          _throwIfCancelled(t, local);
          final name = _nameOf(local);
          final remote = _join(into, name);
          switch (await io.FileSystemEntity.type(local)) {
            case io.FileSystemEntityType.directory:
              final itemDirs = <String>[];
              final itemJobs = <_Job>[];
              try {
                await _planUpload(
                  t,
                  io.Directory(local),
                  remote,
                  itemDirs,
                  itemJobs,
                  name,
                  here,
                );
              } on _LeftOut {
                missing++;
                continue;
              }
              dirs.addAll(itemDirs);
              jobs.addAll(itemJobs);
            case io.FileSystemEntityType.file:
              final size = await io.File(local).length();
              jobs.add(_uploadJob(t, local, remote, size, name, here));
            default:
              _error = _lastFailure = l10n.fmLocalNotFound(local);
              _notify();
              missing++;
          }
        }
        _keepApart(t, dirs, jobs);
        final unmade = await _makeDirs(t, dirs);
        // An empty folder has no file to fail in its place, so those of the
        // unmade ones with nothing in them are counted here.
        missing += unmade.difference({
          for (final d in dirs) dirname(d),
          for (final job in jobs) dirname(job.remote),
        }).length;
        final outcome = await _runJobs(
          t,
          jobs,
          label: l10n.fmUploadingOf,
          resolve: resolve,
          unmade: unmade,
        );
        return (
          files: jobs.length - outcome.skipped.length,
          failed: outcome.failed.length + missing,
        );
      },
    );
  }

  /// [beside] is as for [_existingDir].
  Future<void> _planUpload(
    _Transfer t,
    io.Directory localDir,
    String remoteDir,
    List<String> dirs,
    List<_Job> jobs,
    String item,
    _Listing? beside,
  ) async {
    dirs.add(remoteDir);
    final existing = await _existingDir(t, beside, remoteDir);
    await for (final entity in localDir.list(followLinks: false)) {
      _throwIfCancelled(t, remoteDir);
      final name = _nameOf(entity.path);
      final remote = _join(remoteDir, name);
      if (entity is io.Directory) {
        await _planUpload(t, entity, remote, dirs, jobs, item, existing);
      } else if (entity is io.File) {
        final size = await entity.length();
        jobs.add(_uploadJob(t, entity.path, remote, size, item, existing));
      }
    }
  }

  _Job _uploadJob(
    _Transfer t,
    String local,
    String remote,
    int size,
    String item,
    _Listing? existing,
  ) => _Job(
    item: item,
    remote: remote,
    size: size,
    existing: existing,
    sourceMd5: () async {
      try {
        return md5.convert(await io.File(local).readAsBytes()).toString();
      } catch (e) {
        LogService.warn('[FileManager] md5 $local failed: $e');
        return null;
      }
    },
    run: (target, onProgress) async {
      final List<int> bytes;
      try {
        bytes = await io.File(local).readAsBytes();
      } catch (e) {
        _transferFailed('read local', local, e);
        return false;
      }
      return _write(t, target, bytes, onProgress);
    },
  );

  Future<String> _defaultDownloadDir(String remotePath) async {
    final sep = io.Platform.pathSeparator;
    final relative = remotePath.startsWith('/')
        ? remotePath.substring(1)
        : remotePath;
    final parent = relative.contains('/')
        ? relative.substring(0, relative.lastIndexOf('/'))
        : '';
    final localParent = parent.replaceAll('/', sep);
    final root = await shareCacheDirectory();
    return pathJoin([root.path, localParent]);
  }

  String _normalize(String p) {
    if (p.isEmpty) return '/';
    while (p.length > 1 && p.endsWith('/')) {
      p = p.substring(0, p.length - 1);
    }
    return p;
  }
}

/// Byte-weighted progress over a batch, and over the entry of the destination
/// folder the current file belongs to.
class _BatchProgress {
  _BatchProgress(List<_Job> jobs) : _count = jobs.length {
    for (final job in jobs) {
      _total += job.size;
      _itemTotals[job.item] = (_itemTotals[job.item] ?? 0) + job.size;
    }
  }

  final int _count;
  int _total = 0;
  final _itemTotals = <String, int>{};
  final _itemDone = <String, int>{};
  int _done = 0;
  int _doneCount = 0;
  _Job? _job;
  double file = 0;

  int get itemTotal => _itemTotals[_job?.item] ?? 0;

  double get overall {
    final size = _job?.size ?? 0;
    if (_total > 0) return ((_done + size * file) / _total).clamp(0.0, 1.0);
    if (_count == 0) return 0;
    return ((_doneCount + file) / _count).clamp(0.0, 1.0);
  }

  double get item {
    final job = _job;
    if (job == null) return 0;
    final total = itemTotal;
    if (total <= 0) return file.clamp(0.0, 1.0);
    final done = _itemDone[job.item] ?? 0;
    return ((done + job.size * file) / total).clamp(0.0, 1.0);
  }

  void start(_Job job) {
    _job = job;
    file = 0;
  }

  void finish() {
    final job = _job;
    if (job == null) return;
    _done += job.size;
    _doneCount++;
    _itemDone[job.item] = (_itemDone[job.item] ?? 0) + job.size;
    file = 0;
  }
}
