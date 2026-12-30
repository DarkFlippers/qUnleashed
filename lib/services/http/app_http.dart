import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../logging.dart';
import '../servers.dart';

class AppHttpException implements Exception {
  AppHttpException(this.statusCode, this.url, [this.body]);

  final int statusCode;
  final String url;
  final String? body;

  @override
  String toString() =>
      'AppHttpException($statusCode, $url${body == null ? '' : ', $body'})';
}

/// Whether [e] is the network between the app and a server, rather than a
/// fault of the app's own or of what the server holds.
///
/// [io.IOException] rather than `SocketException`, so a TLS handshake, a
/// truncated response and a redirect loop are covered too: a stale root
/// certificate or a skewed clock is somebody's network. A
/// [io.FileSystemException] is one as well, and is not: a download that ran
/// out of disk is no reason to send anybody after their connection.
///
/// An error status counts, except one saying the document is not there. A
/// 403 or a 451 is the server or its CDN refusing this network or region,
/// and a 5xx passes; a 404 or 410 is about the document - a feed that moved, a
/// build the server has since replaced - and no other network has it either. A
/// block page from the user's own network rarely poses as one: over HTTPS it
/// fails the handshake, unless a proxy the OS trusts is inspecting the traffic
/// - and those answer 403, which counts, or 200 with a page of HTML, which
/// this cannot see: that is a [FormatException] to whoever reads JSON, and a
/// file that fails its checksum, or does not unpack, to whoever downloads one.
bool isNetworkFailure(Object e) =>
    (e is io.IOException && e is! io.FileSystemException) ||
    e is TimeoutException ||
    (e is AppHttpException && !_gone.contains(e.statusCode));

const _gone = {io.HttpStatus.notFound, io.HttpStatus.gone};

bool _needsMirrorStatus(int status) =>
    status == 403 || status == 451 || (status >= 500 && status < 600);

final class _Attempt {
  _Attempt.response(io.HttpClientResponse this.response, this.uri)
    : error = null;

  _Attempt.error(this.error, this.uri) : response = null;

  final io.HttpClientResponse? response;
  final Object? error;
  final Uri uri;

  bool get failed => error != null || _needsMirrorStatus(response!.statusCode);

  Future<void> discard() async {
    final res = response;
    if (res == null) return;
    try {
      await res.listen(null).cancel();
    } catch (e) {
      LogService.trace('[AppHttp] could not release $uri: $e');
    }
  }
}

/// Whether [e] says the host never answered, as opposed to answering or the
/// app faulting on its own.
///
/// The connection half of [isNetworkFailure], without its status half: inside
/// an exchange there is no status yet - a status *is* an answer - so only the
/// connection's own failures count here. An [io.FileSystemException] is an
/// [io.IOException] and is not one of these: a download that ran out of disk
/// is no reason to ask another server for the same bytes.
bool _unreached(Object e) =>
    (e is io.IOException && e is! io.FileSystemException) ||
    e is TimeoutException;

/// One finished HTTP exchange, for whoever is recording them.
///
/// A value rather than a span, because `AppHttp` must not import the Sentry
/// SDK - ADR 0013 §2 keeps that to one folder, and
/// `test/sentry_import_guard_test.dart` holds it. `lib/services/telemetry/`
/// turns these into spans.
///
/// Reported after the fact, which the SDK supports: `startChild` takes a
/// `startTimestamp` and `finish` an `endTimestamp`, so a span recorded on the
/// way out is timed exactly as one opened on the way in. That is what lets the
/// seam be a plain callback instead of something that has to wrap the request.
class HttpExchange {
  const HttpExchange({
    required this.method,
    required this.uri,
    required this.startedAt,
    required this.endedAt,
    this.status,
    this.error,
  });

  final String method;

  /// The URL actually requested.
  final Uri uri;

  final DateTime startedAt;
  final DateTime endedAt;

  /// The response status, or null when no response arrived - a DNS failure, a
  /// refused connection, a timeout before headers. Absence is null rather than
  /// `0`, ADR 0009.
  final int? status;

  /// What the exchange threw, or null when it did not.
  final Object? error;

  Duration get elapsed => endedAt.difference(startedAt);

  bool get ok => error == null;
}

/// Where finished exchanges go, or nowhere.
///
/// Null until something installs one, like `LogService.keptSink` and
/// `guardedFailureSink`: this file knows there may be a reader and nothing
/// about who it is.
typedef HttpExchangeSink = void Function(HttpExchange exchange);

/// Single shared HTTP client for the whole app: connections are kept alive
/// between requests instead of paying TCP+TLS setup per call. Never close it
/// from feature code — page-level `close()` methods must only stop issuing
/// new requests.
class AppHttp {
  /// Set by `lib/services/telemetry/` while reporting is on.
  static HttpExchangeSink? exchangeSink;

  /// Which host a request goes to, set by `_initCore` from the server
  /// settings.
  ///
  /// Null until something installs one, like [exchangeSink]: this file knows
  /// there may be a chooser and nothing about who it is. Null means every URI
  /// is fetched on its own host, which is what every existing test gets.
  static ServerRouter? serverRouter;

  /// Runs [exchange] and reports what it did, once.
  static Future<T> _observed<T>(
    String method,
    Uri uri,
    Future<T> Function(
      void Function(int status) noteStatus,
      void Function(Uri uri) noteUri,
    )
    exchange,
  ) async {
    final sink = exchangeSink;
    if (sink == null) return exchange(_ignoreStatus, _ignoreUri);

    final startedAt = DateTime.now();
    int? status;
    var served = uri;
    final T ok;
    try {
      final value = await exchange((s) => status = s, (u) => served = u);
      ok = value;
    } catch (e) {
      final code = e is AppHttpException ? e.statusCode : status;
      _report(sink, method, served, startedAt, code, e);
      rethrow;
    }
    _report(sink, method, served, startedAt, status, null);
    return ok;
  }

  static void _ignoreStatus(int status) {}

  static void _ignoreUri(Uri uri) {}

  /// Hands one exchange to the sink without letting it cost the request.
  ///
  /// The request has already succeeded or failed by the time this runs, and a
  /// recorder that throws must not turn a good answer into an exception the
  /// caller never expected. Reported through [LogService.warn] rather than
  /// swallowed, because a sink that always throws is a reporting feature that
  /// silently does nothing.
  static void _report(
    HttpExchangeSink sink,
    String method,
    Uri uri,
    DateTime startedAt,
    int? status,
    Object? error,
  ) {
    try {
      sink(
        HttpExchange(
          method: method,
          uri: uri,
          startedAt: startedAt,
          endedAt: DateTime.now(),
          status: status,
          error: error,
        ),
      );
    } catch (e) {
      LogService.warn('[AppHttp] the exchange sink threw on $method $uri: $e');
    }
  }

  AppHttp._();

  static const String userAgent = 'qunleashed-app';

  static final io.HttpClient client = io.HttpClient()
    ..connectionTimeout = const Duration(seconds: 25)
    ..userAgent = userAgent;

  /// How long a request may take to produce its response headers.
  ///
  /// [io.HttpClient.connectionTimeout] covers the TCP handshake and nothing
  /// after it, so a server that accepts the connection and then says nothing
  /// - a half-open corporate proxy, a captive portal that stalls past the
  /// handshake, a blackholing mobile link - left every request pending for
  /// the life of the process. `idleTimeout` does not close that: it only
  /// reaps idle pooled connections. #130.
  /// Shortened by tests, which cannot wait half a minute to watch a stall.
  static Duration headersDeadline = const Duration(seconds: 30);

  /// Deadline for the first host tried before trying the other.
  static Duration failoverDeadline = const Duration(seconds: 4);

  /// How long a response body may go without a byte before it is abandoned.
  ///
  /// Between chunks rather than in total, deliberately. Half the call sites
  /// stream something large - a firmware `.tgz`, an IR library, an ATP
  /// bundle - and any fixed total budget breaks those on a slow link, while
  /// a stall is a stall whatever the size.
  /// Shortened by tests, as [headersDeadline].
  static Duration idleDeadline = const Duration(seconds: 30);

  /// [stream] with [idleDeadline] applied.
  ///
  /// The error alone ends an `await for`: the loop throws on it and cancels
  /// the subscription, so there is no sink left for the source to write to
  /// afterwards.
  /// Widens the element type to `List<int>`, which is safe only because
  /// every caller binds a decoder to the result rather than transforming it.
  ///
  /// `stream.transform(utf8.decoder)` would cast the decoder to a transformer
  /// over the stream's *runtime* element type, and the widening here leaves
  /// that as whatever the response carried. Which clients hit it differs: a
  /// real one does not, the mock `flutter_test` installs does - so #199 left
  /// every widget test whose fetch reached that mock throwing a `TypeError`
  /// where it had been given an `AppHttpException`, and nothing failed. See
  /// [getJson] for the other half.
  static Stream<List<int>> _untilStalled(Stream<List<int>> stream, Uri uri) =>
      stream.timeout(
        idleDeadline,
        onTimeout: (sink) =>
            sink.addError(TimeoutException('No data from $uri', idleDeadline)),
      );

  /// Raw exchange on [uri], routed through [serverRouter] when installed.
  static Future<io.HttpClientResponse> get(
    Uri uri, {
    Map<String, String> headers = const {},
  }) async => (await _getRouted(uri, headers: headers)).response;

  static Future<({io.HttpClientResponse response, Uri uri})> _getRouted(
    Uri uri, {
    Map<String, String> headers = const {},
    void Function(Uri uri)? onAttempt,
  }) => _routed(
    uri,
    (host, deadline) => _getOn(uri, host, headers, deadline),
    onAttempt: onAttempt,
  );

  static Future<io.HttpClientResponse> _getOn(
    Uri uri,
    String host,
    Map<String, String> headers,
    Duration deadline,
  ) async {
    final routed = uri.replace(host: host);
    final watch = Stopwatch()..start();
    final req = await client
        .getUrl(routed)
        .timeout(
          deadline,
          onTimeout: () {
            throw TimeoutException('No response from $routed', deadline);
          },
        );
    for (final entry in headers.entries) {
      req.headers.set(entry.key, entry.value);
    }
    final left = deadline - watch.elapsed;
    if (left <= Duration.zero) {
      req.abort();
      throw TimeoutException('No response from $routed', deadline);
    }
    return req.close().timeout(
      left,
      onTimeout: () {
        req.abort();
        throw TimeoutException('No response from $routed', deadline);
      },
    );
  }

  static Future<({io.HttpClientResponse response, Uri uri})> _postRouted(
    Uri uri,
    Object body, {
    Map<String, String> headers = const {},
    void Function(Uri uri)? onAttempt,
  }) => _routed(
    uri,
    (host, deadline) => _postOn(uri, host, body, headers, deadline),
    onAttempt: onAttempt,
  );

  static Future<({io.HttpClientResponse response, Uri uri})> _routed(
    Uri uri,
    Future<io.HttpClientResponse> Function(String host, Duration deadline)
    open, {
    void Function(Uri uri)? onAttempt,
  }) async {
    final router = serverRouter;
    final original = uri.host;
    final mirror = router?.mirrorFor(original);
    if (router == null || mirror == null) {
      final routed = uri.replace(host: original);
      onAttempt?.call(routed);
      return (response: await open(original, headersDeadline), uri: routed);
    }

    Future<_Attempt> tryHost(String host, Duration deadline) async {
      final routed = uri.replace(host: host);
      onAttempt?.call(routed);
      try {
        return _Attempt.response(await open(host, deadline), routed);
      } catch (e) {
        if (!_unreached(e)) rethrow;
        LogService.trace('[AppHttp] $host failed on $routed: $e');
        return _Attempt.error(e, routed);
      }
    }

    final mirrorFirst = router.prefersMirror(original);
    final firstHost = mirrorFirst ? mirror : original;
    final secondHost = mirrorFirst ? original : mirror;

    // The original gets the short deadline and the mirror the full one,
    // whichever order they are tried in: a slow original gives way quickly,
    // while a slow mirror - the host known to work when remembered - gets
    // time to answer.
    final first = await tryHost(
      firstHost,
      firstHost == mirror ? headersDeadline : failoverDeadline,
    );
    if (!first.failed) {
      return (response: first.response!, uri: first.uri);
    }
    if (mirrorFirst) router.forgetMirror(original);

    final second = await tryHost(
      secondHost,
      secondHost == mirror ? headersDeadline : failoverDeadline,
    );
    if (!second.failed) {
      await first.discard();
      if (secondHost == mirror) router.rememberMirror(original);
      return (response: second.response!, uri: second.uri);
    }
    await second.discard();
    if (first.response != null) {
      return (response: first.response!, uri: first.uri);
    }
    throw first.error!;
  }

  static Future<dynamic> getJson(
    Uri uri, {
    Map<String, String> headers = const {},
  }) => _observed('GET', uri, (noteStatus, noteUri) async {
    final routed = await _getRouted(
      uri,
      headers: {io.HttpHeaders.acceptHeader: 'application/json', ...headers},
      onAttempt: noteUri,
    );
    final res = routed.response;
    final served = routed.uri;
    noteUri(served);
    noteStatus(res.statusCode);
    // `bind` avoids casting the decoder to the widened stream type.
    final text = await utf8.decoder.bind(_untilStalled(res, served)).join();
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw AppHttpException(res.statusCode, served.toString(), text);
    }
    return _decodeText(text);
  });

  static Future<dynamic> postJson(
    Uri uri,
    Object body, {
    Map<String, String> headers = const {},
  }) => _observed('POST', uri, (noteStatus, noteUri) async {
    final routed = await _postRouted(
      uri,
      body,
      headers: headers,
      onAttempt: noteUri,
    );
    final res = routed.response;
    final served = routed.uri;
    noteUri(served);
    noteStatus(res.statusCode);
    final text = await utf8.decoder.bind(_untilStalled(res, served)).join();
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw AppHttpException(res.statusCode, served.toString(), text);
    }
    return _decodeText(text);
  });

  static Future<io.HttpClientResponse> _postOn(
    Uri uri,
    String host,
    Object body,
    Map<String, String> headers,
    Duration deadline,
  ) async {
    final routed = uri.replace(host: host);
    final watch = Stopwatch()..start();
    final req = await client
        .postUrl(routed)
        .timeout(
          deadline,
          onTimeout: () {
            throw TimeoutException('No response from $routed', deadline);
          },
        );
    req.headers
      ..set(io.HttpHeaders.acceptHeader, 'application/json')
      ..set(io.HttpHeaders.contentTypeHeader, 'application/json');
    for (final entry in headers.entries) {
      req.headers.set(entry.key, entry.value);
    }
    req.write(jsonEncode(body));
    final left = deadline - watch.elapsed;
    if (left <= Duration.zero) {
      req.abort();
      throw TimeoutException('No response from $routed', deadline);
    }
    return req.close().timeout(
      left,
      onTimeout: () {
        req.abort();
        throw TimeoutException('No response from $routed', deadline);
      },
    );
  }

  static io.Directory? _jsonCacheDir;

  /// The on-disk JSON HTTP cache directory (inside the app support container).
  /// Exposed so the Storage settings can report its size and clear it.
  static Future<io.Directory> httpCacheDirectory() => _ensureJsonCacheDir();

  /// Puts both deadlines back to what a shipped build uses.
  @visibleForTesting
  static void debugResetDeadlines() {
    headersDeadline = const Duration(seconds: 30);
    failoverDeadline = const Duration(seconds: 4);
    idleDeadline = const Duration(seconds: 30);
  }

  /// Points the cache at a directory of the caller's choosing.
  ///
  /// For tests only: the real path comes from the platform's app-support
  /// container, which a unit test has no plugin to resolve, and without this
  /// none of the caching behaviour - the TTL, revalidation, the stale copy
  /// that makes screens work offline - can be exercised at all.
  @visibleForTesting
  static set jsonCacheDirectory(io.Directory? dir) => _jsonCacheDir = dir;

  static Future<io.Directory> _ensureJsonCacheDir() async {
    final existing = _jsonCacheDir;
    if (existing != null) return existing;
    final support = await getApplicationSupportDirectory();
    final dir = io.Directory(
      '${support.path}${io.Platform.pathSeparator}http_cache',
    );
    await dir.create(recursive: true);
    return _jsonCacheDir = dir;
  }

  /// GET JSON through a disk cache. An entry younger than [ttl] is served
  /// without touching the network; a stale entry is revalidated with
  /// If-None-Match (a 304 costs no body transfer); when the network fails the
  /// stale copy is returned if one exists, so cached screens work offline.
  static Future<dynamic> getJsonCached(
    Uri uri, {
    Duration ttl = const Duration(minutes: 5),
    Map<String, String> headers = const {},
  }) async {
    _CachePaths? paths;
    _JsonCacheEntry? cached;
    try {
      final dir = await _ensureJsonCacheDir();
      final key = sha256.convert(utf8.encode(uri.toString())).toString();
      paths = _CachePaths(dir, key);
      cached = await _JsonCacheEntry.read(paths);
    } catch (e) {
      // Everything below still works: `cached` stays null and the call goes
      // to the network. What it costs is the offline copy - a user with no
      // connection gets a network error where they had a screen - so the
      // reason the cache was skipped is the one thing worth keeping.
      LogService.warn('[Http] cache unreadable for $uri: $e');
    }

    if (cached != null && DateTime.now().difference(cached.fetchedAt) < ttl) {
      final hit = await _tryDecodeBodyFile(cached.bodyFile);
      if (hit.ok) return hit.value;
      // Unusable, so fall through to the fetch below rather than serve it.
      cached = null;
    }

    // Only the fetch is guarded, and the body is decoded after it: falling back
    // to a stale copy is the answer to a network failure, not to a response
    // that arrived and will not parse. Returning a decode from inside the try
    // would put it back under the catch, which answers failure with the same
    // stale copy - spawning a second isolate to redo the work that just failed.
    //
    // Exactly one of these is set below: a 304 leaves the body already on disk
    // current, anything else produces a fresh one.
    String? fresh;
    String? freshEtag;
    io.File? unchanged;
    try {
      // Observed around the request only, not around the whole method. A hit
      // that never revalidates returns above this and makes no exchange, so
      // there is nothing to report - a span for it would show the app talking
      // to a server it did not touch. The cache reads and the isolate decode
      // are outside it for the same reason: they are not the network.
      //
      // The stale-copy fallback below is outside too, so a failed exchange is
      // reported as failed even when the caller is served from disk and never
      // learns that anything went wrong. That is the case most worth seeing.
      await _observed('GET', uri, (noteStatus, noteUri) async {
        // Re-read into a local so `cached.etag` stays promoted below.
        final entry = cached;
        final etag = entry?.etag ?? '';
        final routed = await _getRouted(
          uri,
          headers: {
            io.HttpHeaders.acceptHeader: 'application/json',
            if (etag.isNotEmpty) io.HttpHeaders.ifNoneMatchHeader: etag,
            ...headers,
          },
          onAttempt: noteUri,
        );
        final res = routed.response;
        final served = routed.uri;
        noteUri(served);
        noteStatus(res.statusCode);
        if (res.statusCode == io.HttpStatus.notModified && entry != null) {
          await res.drain<void>();
          final rotated = res.headers.value(io.HttpHeaders.etagHeader);
          if (paths != null) {
            await _JsonCacheEntry.stamp(paths, rotated ?? entry.etag);
          }
          unchanged = entry.bodyFile;
        } else {
          final text = await utf8.decoder
              .bind(_untilStalled(res, served))
              .join();
          if (res.statusCode < 200 || res.statusCode >= 300) {
            throw AppHttpException(res.statusCode, served.toString(), text);
          }
          fresh = text;
          freshEtag = res.headers.value(io.HttpHeaders.etagHeader) ?? '';
        }
      });
    } catch (_) {
      // The stale copy is the answer to a network failure - but only if it
      // reads. If it does not, the caller needs the network error that sent us
      // here, not a parse error about the fallback.
      if (cached != null) {
        final stale = await _tryDecodeBodyFile(cached.bodyFile);
        if (stale.ok) return stale.value;
      }
      rethrow;
    }
    // Freshly fetched, so the text is already in this isolate: hand it over
    // rather than making the isolate read back what we just wrote.
    final body = fresh;
    if (body != null) {
      // Decoded before it is stored, and outside the try so a parse failure is
      // not answered with the stale copy. A captive portal replies 200 with an
      // HTML login page; caching that would overwrite a good entry with
      // something that can never be served, taking the offline copy with it.
      final decoded = await _decodeText(body);
      // An empty response is not cached either: a zero-length body on disk is
      // exactly what damage looks like, and it must stay unambiguous.
      if (paths != null && body.isNotEmpty) {
        try {
          await _JsonCacheEntry.store(paths, etag: freshEtag ?? '', body: body);
        } catch (e) {
          // The answer is already on its way to the caller, so this is not a
          // failure they see now. It is the one they see next time, offline,
          // with nothing on disk and no record of why.
          LogService.warn('[Http] could not cache $uri: $e');
        }
      }
      return decoded;
    }
    final file = unchanged;
    if (file != null) {
      final revalidated = await _tryDecodeBodyFile(file);
      if (revalidated.ok) return revalidated.value;
      // The server says our copy is current and it will not parse. There is
      // nothing to serve now; the next open reads the same file, treats it as
      // a miss and refetches, so this heals itself rather than sticking.
      throw const FormatException('cached body unreadable after revalidation');
    }
    throw StateError('revalidation produced neither a body nor a cache hit');
  }

  /// Parses a body that is already in this isolate, off the calling isolate.
  ///
  /// An empty *response* decodes to null, which is a legitimate answer from a
  /// server. That is the opposite of [_readAndDecodeJson], where an empty
  /// *file* is damage - and the difference is why an empty response is never
  /// written to the cache in the first place.
  static Future<dynamic> _decodeText(String text) {
    if (text.isEmpty) return Future.value();
    return compute(jsonDecode, text);
  }

  /// Parses a cached body without touching it on the calling isolate: the
  /// isolate is given the path and does the read, the UTF-8 decode and the
  /// parse. This is the whole point of splitting the body out of the entry.
  static Future<dynamic> _decodeBodyFile(io.File file) =>
      compute(_readAndDecodeJson, file.path);

  /// Decodes a cached body, reporting a bad file rather than throwing.
  ///
  /// Every caller answers an unusable cache entry the same way - treat it as
  /// absent - and two of them must not let a parse error stand in for the
  /// reason they were reached: the offline path would report a truncated file
  /// instead of the connection failure that sent it there.
  ///
  /// Only these two exceptions mean the file itself is unusable. Anything else
  /// - an isolate that will not spawn under memory pressure, most of all - is
  /// not a cache fault and must propagate, or every open silently refetches
  /// with no way to tell the two apart.
  static Future<({bool ok, dynamic value})> _tryDecodeBodyFile(
    io.File file,
  ) async {
    try {
      return (ok: true, value: await _decodeBodyFile(file));
    } on FormatException {
      return (ok: false, value: null);
    } on io.FileSystemException {
      return (ok: false, value: null);
    }
  }

  static Future<Uint8List> getBytes(
    Uri uri, {
    Map<String, String> headers = const {},
    void Function(int received, int? total)? onProgress,
  }) => _observed('GET', uri, (noteStatus, noteUri) async {
    final routed = await _getRouted(uri, headers: headers, onAttempt: noteUri);
    final res = routed.response;
    final served = routed.uri;
    noteUri(served);
    noteStatus(res.statusCode);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final text = await utf8.decoder.bind(_untilStalled(res, served)).join();
      throw AppHttpException(res.statusCode, served.toString(), text);
    }
    final total = res.contentLength > 0 ? res.contentLength : null;
    final out = BytesBuilder(copy: false);
    onProgress?.call(0, total);
    await for (final chunk in _untilStalled(res, served)) {
      out.add(chunk);
      onProgress?.call(out.length, total);
    }
    return out.takeBytes();
  });

  /// Streams [uri] into [savePath], replacing whatever is there. A download
  /// that fails removes what it wrote: the caller is left with the whole body
  /// or with nothing.
  ///
  /// Every write is awaited, so a disk that refuses the bytes - a full one,
  /// most of all - fails this call at the chunk it refused. It used to `add`
  /// each chunk to a `File.openWrite()` sink and `flush` at the end. An
  /// `IOSink` reports a write that fails while no flush is pending through
  /// `done` alone, and nothing listened there: the error reached the zone as
  /// uncaught, and the `flush` that followed waited on a future that was never
  /// going to complete. A firmware install on a full disk sat on
  /// "Downloading" until the app was closed, and its temporary directory was
  /// never removed. QUNLEASHED-47.
  ///
  /// Opened before the request goes out, so a destination that cannot be
  /// opened for writing - a missing folder, no permission - fails without
  /// fetching anything.
  static Future<void> downloadToFile(
    Uri uri,
    String savePath, {
    Map<String, String> headers = const {},
    void Function(int received, int? total)? onProgress,
  }) async {
    final file = await io.File(savePath).open(mode: io.FileMode.write);
    try {
      await _observed('GET', uri, (noteStatus, noteUri) async {
        final routed = await _getRouted(
          uri,
          headers: headers,
          onAttempt: noteUri,
        );
        final res = routed.response;
        final served = routed.uri;
        noteUri(served);
        noteStatus(res.statusCode);
        if (res.statusCode < 200 || res.statusCode >= 300) {
          await res.listen(null).cancel();
          throw AppHttpException(res.statusCode, served.toString());
        }
        final total = res.contentLength > 0 ? res.contentLength : null;
        var received = 0;
        onProgress?.call(0, total);
        await for (final chunk in _untilStalled(res, served)) {
          await file.writeFrom(chunk);
          received += chunk.length;
          onProgress?.call(received, total);
        }
      });
      // Inside the try: a close that fails leaves a body nobody can trust.
      await file.close();
    } catch (_) {
      await _discardDownload(file, savePath);
      rethrow;
    }
  }

  /// Closes and deletes a download that failed.
  ///
  /// Never throws: the failure that brought it here is the one the caller has
  /// to see, and a throw here, before the rethrow, would replace it. Deleted
  /// here rather than left to the caller because not every caller cleaned up
  /// after a failure - the infrared library download did not - and on a full
  /// disk the partial file is exactly the space that ran out.
  static Future<void> _discardDownload(
    io.RandomAccessFile file,
    String path,
  ) async {
    // Apart from the delete: a close that fails, or one already attempted,
    // must not keep the partial file on disk.
    try {
      await file.close();
    } catch (e) {
      LogService.warn('[Http] could not close the failed download $path: $e');
    }
    try {
      await io.File(path).delete();
    } catch (e) {
      LogService.warn('[Http] could not remove the failed download $path: $e');
    }
  }
}

/// Reads and parses a JSON file. Runs inside a [compute] isolate, so it must
/// stay top-level and take nothing but the path.
Future<dynamic> _readAndDecodeJson(String path) async {
  final text = await io.File(path).readAsString();
  // An empty cache file is damage, never a value: an empty response is not
  // stored in the first place. Throwing is what lets the callers treat it as a
  // miss - returning null here made a destroyed entry look like a successful
  // hit that decoded to nothing, and no guard could tell the difference.
  if (text.isEmpty) throw const FormatException('empty cache body');
  return jsonDecode(text);
}

/// The three files one cache key can occupy: the metadata, the raw body, and
/// the single pre-split file an older build may have left behind.
class _CachePaths {
  _CachePaths(io.Directory dir, String key)
    : meta = io.File('${dir.path}${io.Platform.pathSeparator}$key.meta'),
      body = io.File('${dir.path}${io.Platform.pathSeparator}$key.body'),
      legacy = io.File('${dir.path}${io.Platform.pathSeparator}$key.json');

  final io.File meta;
  final io.File body;
  final io.File legacy;
}

/// A cache entry's metadata, plus where its body is. The body deliberately is
/// not a field: holding it here is what forced the whole payload through the
/// calling isolate, since reading the entry meant unescaping the body out of
/// the same JSON object.
class _JsonCacheEntry {
  _JsonCacheEntry({
    required this.etag,
    required this.fetchedAt,
    required this.bodyFile,
  });

  final String etag;
  final DateTime fetchedAt;
  final io.File bodyFile;

  static Future<_JsonCacheEntry?> read(_CachePaths paths) async {
    try {
      if (await paths.meta.exists() && await paths.body.exists()) {
        // Tens of bytes, so decoding it here costs nothing measurable.
        final data = jsonDecode(await paths.meta.readAsString());
        if (data is! Map<String, dynamic>) return null;
        final fetchedAtMs = (data['fetched_at'] as num?)?.toInt();
        if (fetchedAtMs == null) return null;
        return _JsonCacheEntry(
          etag: (data['etag'] as String?) ?? '',
          fetchedAt: DateTime.fromMillisecondsSinceEpoch(fetchedAtMs),
          bodyFile: paths.body,
        );
      }
    } catch (e) {
      // A pair that is on disk and will not read: a meta file truncated by a
      // process that died mid-write, or one this version no longer
      // understands. Treating it as absent is right - the network still
      // answers - but it is a cache that will fail this way every time until
      // something overwrites it, and it used to say nothing.
      LogService.warn('[Http] cache entry unreadable: $e');
      return null;
    }
    return _migrate(paths);
  }

  /// Splits a pre-split-format entry into the pair and returns it.
  ///
  /// Here only so an upgrade does not throw away a cache an offline user is
  /// relying on - the stale copy is what makes cached screens work with no
  /// network. The decode runs in an isolate because it is exactly the
  /// whole-body unescape the new format exists to keep off the UI isolate, and
  /// the old file is deleted once split, so this runs at most once per entry.
  static Future<_JsonCacheEntry?> _migrate(_CachePaths paths) async {
    try {
      if (!await paths.legacy.exists()) return null;
      final data = await compute(_readAndDecodeJson, paths.legacy.path);
      if (data is! Map) return null;
      final fetchedAtMs = (data['fetched_at'] as num?)?.toInt();
      final body = data['body'] as String?;
      if (fetchedAtMs == null || body == null) return null;
      final etag = (data['etag'] as String?) ?? '';
      // store throws if either half failed, so reaching the delete means the
      // new pair is on disk. The legacy file is the only copy until then, and
      // removing it on a half-completed write is how an offline user loses
      // their cache for good.
      await store(paths, etag: etag, body: body, fetchedAtMs: fetchedAtMs);
      // Cleanup, so its failure - including losing the race with a concurrent
      // call that already deleted it - must not discard the migrated entry.
      try {
        await paths.legacy.delete();
      } catch (e) {
        // Migrated and then not cleaned up. Harmless twice over - the new
        // pair is on disk and the next migration finds nothing to do - but a
        // file that will not delete is worth knowing about before the rest of
        // the cache meets the same permission.
        LogService.warn('[Http] left a migrated cache file behind: $e');
      }
      return _JsonCacheEntry(
        etag: etag,
        fetchedAt: DateTime.fromMillisecondsSinceEpoch(fetchedAtMs),
        bodyFile: paths.body,
      );
    } catch (_) {
      return null;
    }
  }

  /// Writes the body beside its target and renames it into place, then the
  /// metadata.
  ///
  /// The rename is what makes an overwrite safe. Writing in place truncates
  /// first, so a crash or a full disk mid-write used to leave a zero-length
  /// body next to metadata that was still intact and still inside its TTL -
  /// a cache hit that decoded to null, healed its own timestamp on the next
  /// 304, and never refetched. A rename is atomic, so a reader sees either the
  /// previous complete body or the new one.
  ///
  /// Metadata goes last. On a first write a crash between the two leaves no
  /// metadata, which reads as a miss. On an overwrite it leaves the previous
  /// metadata against the new body: an older timestamp and a stale validator,
  /// so the next read revalidates and corrects itself.
  ///
  /// Throws if either write fails. Callers that delete another copy of the
  /// body depend on hearing about it.
  static Future<void> store(
    _CachePaths paths, {
    required String etag,
    required String body,
    int? fetchedAtMs,
  }) async {
    final tmp = io.File('${paths.body.path}.tmp');
    try {
      await tmp.writeAsString(body, flush: true);
      await tmp.rename(paths.body.path);
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      rethrow;
    }
    await _writeMeta(paths, etag, fetchedAtMs);
  }

  /// Not flushed, deliberately. The body above is fsynced before its rename
  /// because that is what makes the swap atomic; this is ~46 bytes whose loss
  /// costs one revalidation round trip, and fsyncing it measured 1.8ms - most
  /// of the cost of a 304, which is the most frequent write there is. The
  /// ordering [store] documents comes from the await and the rename, not from
  /// this flush: a crash preserves page-cache order, and a power loss leaves
  /// no metadata, which reads as a miss.
  static Future<void> _writeMeta(
    _CachePaths paths,
    String etag,
    int? fetchedAtMs,
  ) => paths.meta.writeAsString(
    jsonEncode({
      'etag': etag,
      'fetched_at': fetchedAtMs ?? DateTime.now().millisecondsSinceEpoch,
    }),
  );

  /// Re-stamps the metadata after a 304, best-effort on purpose: the body on
  /// disk is valid either way, so failing here costs one revalidation round
  /// trip rather than correctness.
  static Future<void> stamp(_CachePaths paths, String etag) async {
    try {
      await _writeMeta(paths, etag, null);
    } catch (_) {}
  }
}
