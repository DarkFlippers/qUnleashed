import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import '../../../services/guarded.dart';
import '../../../services/http/app_http.dart';
import '../../../services/logging.dart';
import 'catalog_api.dart';

class AnimationFiles {
  AnimationFiles({
    required this.api,
    this.rateLimitPause = const Duration(seconds: 10),
  });

  final AppsCatalogApi api;

  /// How long every fetch waits after the server answered 429.
  final Duration rateLimitPause;

  static const int _maxRunning = 4;
  static const Duration _spacing = Duration(milliseconds: 125);

  /// How many times one frame is put back after a 429 before it is given up.
  static const int _maxRateLimited = 3;

  /// In compressed source frames, about 670 bytes each, so ~350 KB.
  static const int _maxCached = 512;

  /// Frames of the endpoint the last read asked, and of no other: a server
  /// switched away from is not read again until it is switched back, and its
  /// frames are fetched anew then.
  final LinkedHashMap<String, Uint8List> _cache = LinkedHashMap();
  String? _cachedEndpoint;
  final Map<String, _FileJob> _pending = {};
  final Queue<_FileJob> _queue = Queue();
  int _running = 0;
  DateTime _nextStart = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _wake;

  Future<Uint8List?> read(
    String versionId,
    String name, {
    required bool Function() wanted,
  }) {
    final endpoint = api.endpoint;
    if (endpoint != _cachedEndpoint) {
      _cache.clear();
      _cachedEndpoint = endpoint;
    }
    final key = '$endpoint/$versionId/$name';
    final hit = _cache.remove(key);
    if (hit != null) {
      _cache[key] = hit;
      return Future.value(hit);
    }
    final pending = _pending[key];
    if (pending != null) {
      pending.wanted.add(wanted);
      return pending.done.future;
    }
    final job = _FileJob(key, endpoint, versionId, name)..wanted.add(wanted);
    _pending[key] = job;
    _queue.add(job);
    _pump();
    return job.done.future;
  }

  void _pump() {
    _wake?.cancel();
    _wake = null;
    while (_running < _maxRunning && _queue.isNotEmpty) {
      final job = _queue.first;
      if (!job.isWanted || job.endpoint != api.endpoint) {
        _queue.removeFirst();
        _finish(job, null);
        continue;
      }
      final now = DateTime.now();
      if (now.isBefore(_nextStart)) {
        _wake = Timer(_nextStart.difference(now), _pump);
        return;
      }
      _queue.removeFirst();
      _running++;
      _nextStart = now.add(_spacing);
      unawaited(guarded('[Animations] fetch ${job.key}', () => _run(job)));
    }
  }

  Future<void> _run(_FileJob job) async {
    try {
      final bytes = await api.fetchAnimationFile(job.versionId, job.name);
      if (job.endpoint != api.endpoint) {
        _finish(job, null);
        return;
      }
      _cache[job.key] = bytes;
      while (_cache.length > _maxCached) {
        _cache.remove(_cache.keys.first);
      }
      _finish(job, bytes);
    } on AppHttpException catch (e) {
      if (e.statusCode == 429 && job.rateLimited < _maxRateLimited) {
        job.rateLimited++;
        _nextStart = DateTime.now().add(rateLimitPause);
        _queue.addFirst(job);
      } else {
        _giveUp(
          job,
          e.statusCode == 429 ? '$e, after $_maxRateLimited retries' : e,
        );
      }
    } catch (e) {
      // A signature refusal arrives here too: frames come through the signed
      // path.
      _giveUp(job, e);
    } finally {
      _running--;
      _pump();
    }
  }

  /// The frame will not load. The preview simply goes without it, so the
  /// user is told nothing, and this line is the only record of why.
  void _giveUp(_FileJob job, Object cause) {
    LogService.caught('[Animations] ${job.key}: $cause');
    _finish(job, null);
  }

  void _finish(_FileJob job, Uint8List? bytes) {
    _pending.remove(job.key);
    if (!job.done.isCompleted) job.done.complete(bytes);
  }
}

class _FileJob {
  _FileJob(this.key, this.endpoint, this.versionId, this.name);

  final String key;
  final String endpoint;
  final String versionId;
  final String name;
  final List<bool Function()> wanted = [];
  final Completer<Uint8List?> done = Completer<Uint8List?>();

  /// How many times the server answered 429 for this frame.
  int rateLimited = 0;

  bool get isWanted => wanted.any((w) => w());
}
