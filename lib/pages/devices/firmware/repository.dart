import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../../components/config.dart';
import '../../../services/http/app_http.dart';
import '../../../services/logging.dart';
import 'directory.dart';

class FirmwareRepository extends ChangeNotifier {
  FirmwareRepository._();
  static final FirmwareRepository instance = FirmwareRepository._();

  /// How long a fetch may run before it counts as failed.
  ///
  /// The two directory documents are tens of kilobytes, so this is a whole-
  /// operation budget rather than an idle allowance. Without it a server that accepts
  /// the connection and then never answers leaves the request pending for the
  /// life of the process - #118's own bug by a second route, and the one a
  /// catch cannot see: nothing throws, so nothing is recorded, [_loading] is
  /// never released, and the card reads Checking… until the app restarts.
  ///
  /// A whole-operation deadline here rather than in `AppHttp`, which needs to
  /// let large downloads run long - #130. Its own deadlines, on the headers
  /// and on each idle gap, start later than this one, after the cache read
  /// and the connect, so this runs out first on a server that says nothing.
  static const Duration _deadline = Duration(seconds: 30);

  final Set<String> _loading = {};

  /// What the last failed attempt for a firmware was, absent once one succeeds.
  ///
  /// The reason and its classification, not just the fact, because
  /// [_recordFailure] says a failure again once it is no longer the same one.
  final Map<String, ({String reason, bool network})> _failed = {};

  /// Presses of retry per firmware, numbering the log line a failed one gets.
  /// A press that succeeded or started nothing still counts, so the numbers
  /// in the log can skip.
  final Map<String, int> _retries = {};

  FirmwareDirectory? directoryFor(FirmwareEntry entry) =>
      parserForEntry(entry).cached;

  /// Whether a fetch for [entry] is in flight.
  ///
  /// Read [stateFor] instead. This and [failedFor] are the two facts it
  /// combines, and asking them separately is what left the precedence between
  /// them for every caller to get right on its own.
  @visibleForTesting
  bool isLoading(FirmwareEntry entry) => _loading.contains(entry.shortName);

  /// Whether the most recent attempt at [entry]'s directory failed.
  ///
  /// Read [stateFor] instead - see [isLoading]. Not the same as having no
  /// directory: a refresh that fails leaves the previous one standing.
  @visibleForTesting
  bool failedFor(FirmwareEntry entry) => _failed.containsKey(entry.shortName);

  /// What [entry]'s directory is doing, as one value.
  ///
  /// A fetch in flight wins over everything: a retry after a failure should
  /// read as checking, not as the failure it is retrying. Past that, a failure
  /// is worth saying even when an older directory is still on screen, and only
  /// a directory that arrived without a failure after it is [ready].
  ///
  /// A failure says which kind it was, by the same classification that picks
  /// its log level: the user's network can be retried, an answer this app
  /// cannot read cannot. See [FirmwareFetchState.unreadable].
  FirmwareFetchState stateFor(FirmwareEntry entry) {
    if (isLoading(entry)) return FirmwareFetchState.loading;
    if (_failed[entry.shortName] case final failure?) {
      return failure.network
          ? FirmwareFetchState.failed
          : FirmwareFetchState.unreadable;
    }
    return directoryFor(entry) == null
        ? FirmwareFetchState.loading
        : FirmwareFetchState.ready;
  }

  Future<void> ensure(FirmwareEntry entry) async {
    if (parserForEntry(entry).isFresh) return;
    await _fetch(entry);
  }

  Future<void> prefetchAll() =>
      Future.wait(QAppConfig.firmware.firmwares.map(ensure));

  /// Announces a directory change without fetching one.
  ///
  /// For tests. The alternative is [refresh], which goes to the network - and
  /// on a machine with egress it succeeds and replaces whatever a test had
  /// seeded, making the assertion depend on what the upstream feed happens to
  /// serve that day.
  @visibleForTesting
  void directoryChanged() => notifyListeners();

  /// Drops what this object would otherwise carry from one test to the next.
  ///
  /// Every container, not only the failures: a test that asserts against a
  /// fetch still in flight holds a key in [_loading] until it lets that fetch
  /// finish, and an assertion that fails before then strands the key for the
  /// rest of the process - where it reads as a fetch in flight and makes
  /// [_fetch] return without doing anything, so the next test fails pointing
  /// at the logging rather than at the strand.
  ///
  /// The directory itself lives in [FirmwareParser], so a test that wants a
  /// clean [stateFor] needs `clearCache()` as well.
  @visibleForTesting
  void reset() {
    _loading.clear();
    _failed.clear();
    _retries.clear();
  }

  Future<void> refresh() =>
      Future.wait(QAppConfig.firmware.firmwares.map(_fetch));

  /// Fetches [entry]'s directory again, for a user who asked.
  ///
  /// Not [ensure], which asks nothing while the copy in memory is fresh - and
  /// a fetch can fail with one standing: one that ran past [_deadline], or met
  /// a body that is not a directory. A retry that did nothing would read as
  /// the server failing again.
  ///
  /// A failure is said again even when it is the same one, which no other
  /// path here does - a pull to refresh included, which asks for every
  /// firmware at once and is suppressed like the app's own asking. This is a
  /// person waiting on one card, whose "retry does nothing" report should
  /// find a line for each press. Each line carries the press's number, because
  /// `LogService` drops a body identical to the one before it, and two
  /// presses failing the same way are otherwise identical down to the stack.
  ///
  /// A press while a fetch is already in flight starts nothing and says
  /// nothing: that fetch's own answer is the one coming.
  Future<void> retry(FirmwareEntry entry) {
    final key = entry.shortName;
    final press = _retries[key] = (_retries[key] ?? 0) + 1;
    return _fetch(entry, press: press);
  }

  /// [press] is set for a retry: see [retry].
  Future<void> _fetch(FirmwareEntry entry, {int? press}) async {
    final key = entry.shortName;
    if (_loading.contains(key)) return;
    _loading.add(key);
    notifyListeners();
    try {
      await parserForEntry(entry).fetch().timeout(_deadline);
      // Cleared here rather than on the way in, so [failedFor] describes the
      // most recent attempt rather than the most recent one to get this far.
      // A refresh that fails over a directory already in hand has to stay
      // marked: the directory it leaves standing is the old one.
      _failed.remove(key);
    } catch (e, st) {
      // Not ours to absorb - carrying on past either is undefined.
      if (e is OutOfMemoryError || e is StackOverflowError) rethrow;
      _recordFailure(key, e, st, press: press);
    } finally {
      _loading.remove(key);
      notifyListeners();
    }
  }

  /// Records a failed attempt, and says so unless it is the same one again.
  ///
  /// The record is cleared only by a success, so suppressing on presence alone
  /// hid the case this level split exists for: a launch that failed offline
  /// and then met a feed whose shape had changed recorded the socket error and
  /// nothing after it, because a broken feed never produces the success that
  /// would clear the record. Comparing the reason keeps a genuinely repeating
  /// condition to one line and lets a changed one through.
  ///
  /// Suppressing at all is needed because [ensure] has many callers and no
  /// memory of its own: every `FirmwareController` construction prefetches,
  /// every carousel swipe and push tap asks again, and a failed fetch never
  /// leaves a fresh cache to short-circuit them. `LogService` coalesces only
  /// consecutive identical bodies, and two firmwares failing in turn are not
  /// consecutive, so it cannot do this job here.
  ///
  /// The level splits the two unrelated things that arrive. The user's network
  /// is an expected way to run this app and belongs at warn. Anything else is
  /// the app's own doing - a feed this can no longer read at all (#133), or a
  /// bug - and it lands on every user at once, so it must not be filed
  /// alongside airplane mode.
  ///
  /// [press] numbers a press of retry, which is said every time: see [retry].
  void _recordFailure(String key, Object e, StackTrace st, {int? press}) {
    final network = _isNetwork(e);
    final reason = '$e';
    final previous = _failed[key];
    _failed[key] = (reason: reason, network: network);
    if (press == null &&
        previous != null &&
        previous.reason == reason &&
        previous.network == network) {
      return;
    }
    final message =
        '[Firmware] $key directory fetch failed'
        '${press == null ? '' : ' on retry $press'}: '
        '${LogService.describe(e, st)}';
    if (network) {
      LogService.warn(message);
    } else {
      LogService.error(message);
    }
  }

  /// Whether [e] is the user's network rather than the app's own doing.
  ///
  /// [IOException] rather than `SocketException`, so a TLS handshake, a
  /// truncated response and a redirect loop are covered too: a stale root
  /// certificate or a skewed clock is somebody's network, not a broken feed.
  ///
  /// [FormatException] counts, which is the one judgement call here. A body
  /// that will not parse as JSON at all is a captive portal or a proxy far
  /// more often than a feed regression, because the feed is machine-generated.
  /// A feed that really did change shape parses and then yields nothing the
  /// reader can use, which arrives as a `FirmwareDirectoryUnreadable` - a type
  /// kept deliberately outside this list, and outside `FormatException`, so
  /// that it is filed as the app's own problem. Leave it out.
  ///
  /// An error status counts, except one saying the document is not there. A
  /// 403 or a 451 is the server or its CDN refusing this network or region,
  /// and a 5xx passes; a 404 or 410 is the feed having moved, for every user
  /// at once, and no retry brings it back. A block page from the user's own
  /// network rarely poses as one: over HTTPS it fails the handshake, unless a
  /// proxy the OS trusts is inspecting the traffic - and those answer 403, or
  /// 200 with a page of HTML, both counted here as the network.
  ///
  /// An error status reaches here only for a user with no copy on disk:
  /// `getJsonCached` answers one with the stale copy when it has one. A 200
  /// whose body is not JSON reaches here either way.
  static bool _isNetwork(Object e) =>
      e is IOException ||
      e is TimeoutException ||
      (e is AppHttpException && !_gone.contains(e.statusCode)) ||
      e is FormatException;

  static const _gone = {404, 410};
}
