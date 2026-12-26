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

  /// The full URL. The **query is not** removed here: this object never leaves
  /// the device, and the recorder scrubs what it sends. Doing it here would
  /// take the query out of a value a future consumer might legitimately want
  /// whole.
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
  ///
  /// Wrapped at the methods that own a **complete** exchange - request and
  /// body - rather than at [get], which hands the response back with the body
  /// unread. A span measuring only time-to-headers would read as a 40 ms
  /// firmware download, which is worse than no span. [get] stays unobserved
  /// and says so.
  ///
  /// [exchange] is handed a `noteStatus` because the status is on the
  /// response, which only the body knows about; a success otherwise reports no
  /// code at all. On a failure the status is taken from an
  /// [AppHttpException] when that is what was thrown, since by then the
  /// response has gone.
  ///
  /// Zero cost with no sink: no clock is read and no object is built, which
  /// matters because this is also the shape every local build has.
  static Future<T> _observed<T>(
    String method,
    Uri uri,
    Future<T> Function(void Function(int status) noteStatus) exchange,
  ) async {
    final sink = exchangeSink;
    if (sink == null) return exchange(_ignoreStatus);

    final startedAt = DateTime.now();
    int? status;
    final T ok;
    try {
      final value = await exchange((s) => status = s);
      // Reported **outside** the try, below. Inside it, a throw from the
      // reporter would be caught here, re-reported as the exchange's own
      // failure and rethrown - turning a successful request into an exception
      // the caller never expected, which is the one thing `_report`'s own doc
      // says must not happen.
      ok = value;
    } catch (e) {
      final code = e is AppHttpException ? e.statusCode : status;
      _report(sink, method, uri, startedAt, code, e);
      rethrow;
    }
    _report(sink, method, uri, startedAt, status, null);
    return ok;
  }

  static void _ignoreStatus(int status) {}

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

  /// The raw exchange: the response is returned with its body unread.
  ///
  /// **Not observed.** The caller owns the body, so the only duration this
  /// method could report is time-to-headers - see [_observed]. Every wrapper
  /// below that reads a body is observed instead, so each exchange is counted
  /// exactly once.
  ///
  /// Routed through [serverRouter] when one is installed: the request goes to
  /// whichever host the router picks for [uri]'s host, racing the candidates
  /// on a service's first request when the router says to, and failing over to
  /// the next host when one does not answer. See [ServerRouter].
  static Future<io.HttpClientResponse> get(
    Uri uri, {
    Map<String, String> headers = const {},
  }) => _routed(
    uri,
    headers,
    (host) => _getOn(uri, host, headers),
    allowRace: true,
  );

  /// [get]'s exchange on one specific [host].
  static Future<io.HttpClientResponse> _getOn(
    Uri uri,
    String host,
    Map<String, String> headers,
  ) async {
    final req = await client.getUrl(uri.replace(host: host));
    for (final entry in headers.entries) {
      req.headers.set(entry.key, entry.value);
    }
    return req.close().timeout(
      headersDeadline,
      onTimeout: () {
        // Aborted as well as abandoned: without this the socket stays open
        // and the connection sits in the pool for the next caller to inherit.
        req.abort();
        throw TimeoutException('No response from $uri', headersDeadline);
      },
    );
  }

  /// [uri]'s exchange on whichever host [serverRouter] picks, or on [uri]'s
  /// own host when none is installed.
  ///
  /// [open] performs the exchange on one host. With one candidate - an
  /// unlisted host, or a service with no mirror - it is simply called. With
  /// several, the first request races them when [allowRace] and the router
  /// both say so, and otherwise they are tried in order, a host that fails
  /// before its response giving way to the next.
  static Future<io.HttpClientResponse> _routed(
    Uri uri,
    Map<String, String> headers,
    Future<io.HttpClientResponse> Function(String host) open, {
    bool allowRace = false,
  }) async {
    final router = serverRouter;
    if (router == null) return open(uri.host);
    final hosts = router.candidatesFor(uri.host);
    if (hosts.length == 1) {
      _noteRoute(uri, hosts.single);
      return open(hosts.single);
    }
    if (allowRace && router.races(uri.host)) {
      return _race(uri, hosts, headers, router);
    }
    return _failover(uri, hosts, headers, router, open);
  }

  /// Says which host a request actually goes to, when the router sends it
  /// somewhere its URL does not name.
  ///
  /// The routing is transparent - a request that goes where its URL points
  /// leaves no trace and needs none - so the only exchange worth a log line
  /// is the one whose destination differs from the URL, and the only person
  /// who can tell why a download went somewhere unexpected is reading for
  /// exactly that. `debug` rather than `info`: this is per request, and a
  /// release build folds it away like the rest of the chatty ones.
  static void _noteRoute(Uri uri, String host) {
    if (host != uri.host) {
      LogService.debug('[AppHttp] ${uri.host} -> $host for $uri');
    }
  }

  /// Races every host in [hosts] for [uri]: the first to answer wins.
  ///
  /// Only ever for a GET - the first *download* of a service is what the race
  /// is for, and a POST's body is too small for the loser to matter. Each
  /// candidate keeps its own [headersDeadline], so two servers that both hang
  /// still error rather than wait forever. The losers' requests are aborted
  /// the moment a winner is known, so a loser's body - a five megabyte
  /// firmware, say - never downloads into nowhere; the winner's response is
  /// the one returned and its request is never aborted.
  static Future<io.HttpClientResponse> _race(
    Uri uri,
    List<String> hosts,
    Map<String, String> headers,
    ServerRouter router,
  ) {
    final done = Completer<io.HttpClientResponse>();
    // Every request this race opens, so the winner can abort the losers.
    final opened = <io.HttpClientRequest>[];
    final failures = <Object>[];

    Future<void> attempt(String host) async {
      io.HttpClientRequest? req;
      final startedAt = DateTime.now();
      try {
        LogService.trace('[AppHttp] racing $uri on $host');
        // The timeout covers the whole `getUrl`, DNS resolution included:
        // `connectionTimeout` starts at the TCP handshake, and a resolver
        // that never answers would otherwise leave every candidate hung -
        // `done` would never complete and the download would sit on
        // "Downloading" for the life of the process, saying nothing.
        req = await client
            .getUrl(uri.replace(host: host))
            .timeout(
              headersDeadline,
              onTimeout: () {
                throw TimeoutException(
                  'No response from $uri',
                  headersDeadline,
                );
              },
            );
        opened.add(req);
        for (final entry in headers.entries) {
          req.headers.set(entry.key, entry.value);
        }
        final res = await req.close().timeout(
          headersDeadline,
          onTimeout: () {
            req!.abort();
            throw TimeoutException('No response from $uri', headersDeadline);
          },
        );
        if (done.isCompleted) {
          // Lost the race: this response's body would download into nowhere.
          req.abort();
          return;
        }
        final elapsedMs = DateTime.now().difference(startedAt).inMilliseconds;
        LogService.debug(
          '[AppHttp] race for $uri won by $host in $elapsedMs ms',
        );
        done.complete(res);
        router.remember(uri.host, host);
        for (final other in opened) {
          if (other != req) other.abort();
        }
      } catch (e) {
        final elapsedMs = DateTime.now().difference(startedAt).inMilliseconds;
        LogService.trace(
          '[AppHttp] race on $host failed after $elapsedMs ms: $e',
        );
        if (done.isCompleted) return;
        failures.add(e);
        if (failures.length == hosts.length) {
          // Every host failed before answering. The first failure is what the
          // caller sees - the original's, in practice, being tried first.
          done.completeError(failures.first);
        }
      }
    }

    for (final host in hosts) {
      // [attempt] catches everything inside itself - it completes or errors
      // [done] and never rejects - so there is no rejection for a bare
      // `unawaited` to leak into the zone. `.ignore()` says exactly that.
      attempt(host).ignore();
    }
    return done.future;
  }

  /// Tries [hosts] in order for [uri], remembering the first that answers.
  ///
  /// A host that fails before its response - a refused connection, a failed
  /// handshake, a timeout - is a network failure, so the next host is tried.
  /// Anything else is this host's answer to give: a status, a body that will
  /// not parse, a disk that ran out - none of them is a reason to ask another
  /// server for the same content. When every host fails before answering, the
  /// first failure is rethrown.
  static Future<io.HttpClientResponse> _failover(
    Uri uri,
    List<String> hosts,
    Map<String, String> headers,
    ServerRouter router,
    Future<io.HttpClientResponse> Function(String host) open,
  ) async {
    Object? firstFailure;
    for (final host in hosts) {
      try {
        final res = await open(host);
        router.remember(uri.host, host);
        if (host != hosts.first) {
          LogService.debug(
            '[AppHttp] ${hosts.first} did not answer $uri, $host did',
          );
        }
        return res;
      } catch (e) {
        LogService.trace('[AppHttp] $host failed on $uri: $e');
        if (!_unreached(e)) rethrow;
        firstFailure ??= e;
      }
    }
    throw firstFailure!;
  }

  static Future<dynamic> getJson(
    Uri uri, {
    Map<String, String> headers = const {},
  }) => _observed('GET', uri, (noteStatus) async {
    final res = await get(
      uri,
      headers: {io.HttpHeaders.acceptHeader: 'application/json', ...headers},
    );
    noteStatus(res.statusCode);
    // `utf8.decoder.bind(stream)` rather than `stream.transform(utf8.decoder)`.
    // bind takes a `Stream<List<int>>` and a `Stream<Uint8List>` is one, so
    // nothing is cast; transform goes the other way and casts the decoder to
    // a transformer over the stream's runtime element type. See
    // [_untilStalled].
    final text = await utf8.decoder.bind(_untilStalled(res, uri)).join();
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw AppHttpException(res.statusCode, uri.toString(), text);
    }
    return _decodeText(text);
  });

  /// [uri]'s exchange on whichever host [serverRouter] picks - the same
  /// routing [get] does, failover included. No race: the race is for a
  /// service's first *download*, which is a GET, and a POST's body is small
  /// enough that a losing candidate costs nothing worth aborting.
  static Future<dynamic> postJson(
    Uri uri,
    Object body, {
    Map<String, String> headers = const {},
  }) => _observed('POST', uri, (noteStatus) async {
    final res = await _routed(
      uri,
      headers,
      (host) => _postOn(uri, host, body, headers),
    );
    noteStatus(res.statusCode);
    final text = await utf8.decoder.bind(_untilStalled(res, uri)).join();
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw AppHttpException(res.statusCode, uri.toString(), text);
    }
    return _decodeText(text);
  });

  /// [postJson]'s exchange on one specific [host].
  static Future<io.HttpClientResponse> _postOn(
    Uri uri,
    String host,
    Object body,
    Map<String, String> headers,
  ) async {
    final req = await client.postUrl(uri.replace(host: host));
    req.headers
      ..set(io.HttpHeaders.acceptHeader, 'application/json')
      ..set(io.HttpHeaders.contentTypeHeader, 'application/json');
    for (final entry in headers.entries) {
      req.headers.set(entry.key, entry.value);
    }
    req.write(jsonEncode(body));
    return req.close().timeout(
      headersDeadline,
      onTimeout: () {
        req.abort();
        throw TimeoutException('No response from $uri', headersDeadline);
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
      await _observed('GET', uri, (noteStatus) async {
        // Re-read into a local: Dart will not promote a variable captured by
        // a closure, so the `cached != null` test below would not carry to
        // `cached.etag` without this.
        final entry = cached;
        final etag = entry?.etag ?? '';
        final res = await get(
          uri,
          headers: {
            io.HttpHeaders.acceptHeader: 'application/json',
            if (etag.isNotEmpty) io.HttpHeaders.ifNoneMatchHeader: etag,
            ...headers,
          },
        );
        noteStatus(res.statusCode);
        if (res.statusCode == io.HttpStatus.notModified && entry != null) {
          await res.drain<void>();
          // Only the timestamp moves, and it now lives in its own file - a 304
          // used to rewrite the entire body to disk to re-stamp the TTL.
          // A 304 should carry an ETag and servers do rotate weak validators,
          // so re-stamping with the old one would keep revalidating against a
          // validator the server has already moved past.
          final rotated = res.headers.value(io.HttpHeaders.etagHeader);
          if (paths != null) {
            await _JsonCacheEntry.stamp(paths, rotated ?? entry.etag);
          }
          unchanged = entry.bodyFile;
        } else {
          final text = await utf8.decoder.bind(_untilStalled(res, uri)).join();
          if (res.statusCode < 200 || res.statusCode >= 300) {
            throw AppHttpException(res.statusCode, uri.toString(), text);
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
  }) => _observed('GET', uri, (noteStatus) async {
    final res = await get(uri, headers: headers);
    noteStatus(res.statusCode);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final text = await utf8.decoder.bind(_untilStalled(res, uri)).join();
      throw AppHttpException(res.statusCode, uri.toString(), text);
    }
    final total = res.contentLength > 0 ? res.contentLength : null;
    final out = BytesBuilder(copy: false);
    onProgress?.call(0, total);
    await for (final chunk in _untilStalled(res, uri)) {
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
      await _observed('GET', uri, (noteStatus) async {
        final res = await get(uri, headers: headers);
        noteStatus(res.statusCode);
        if (res.statusCode < 200 || res.statusCode >= 300) {
          // Cancelled rather than left unread: an unread body keeps its
          // connection open and out of the pool. Not read into the exception
          // either - this error's text is logged, and shown for a firmware's
          // 404 or a failed infrared library download, and an error page's
          // HTML is no message.
          await res.listen(null).cancel();
          throw AppHttpException(res.statusCode, uri.toString());
        }
        final total = res.contentLength > 0 ? res.contentLength : null;
        var received = 0;
        onProgress?.call(0, total);
        await for (final chunk in _untilStalled(res, uri)) {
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
