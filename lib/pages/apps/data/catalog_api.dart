import 'dart:convert';
import 'dart:io' as io;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hashes;
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../../services/assembler/built_file.dart';
import '../../../services/http/app_http.dart';
import '../../../services/logging.dart';
import 'models/author.dart';
import 'models/card.dart';
import 'models/category.dart';
import 'models/detail.dart';
import 'models/plan.dart';
import '../../../services/signing/artifact_signature.dart';
import 'catalog_server.dart';

part 'api/catalog_v0_api.dart';
part 'api/catalog_v1_api.dart';

enum AppsSort {
  newUpdates(field: 'updated_at', order: -1),
  oldUpdates(field: 'updated_at', order: 1),
  newReleases(field: 'created_at', order: -1),
  oldReleases(field: 'created_at', order: 1),
  alphabetical(field: 'updated_at', order: -1, v1Field: 'name', v1Order: 1),
  popular(field: 'updated_at', order: -1, v1Field: 'downloads', v1Order: -1),
  popularWeek(
    field: 'updated_at',
    order: -1,
    v1Field: 'downloads_week',
    v1Order: -1,
  );

  final String field;
  final int order;
  final String? v1Field;
  final int v1Order;
  const AppsSort({
    required this.field,
    required this.order,
    this.v1Field,
    this.v1Order = -1,
  });
}

class AppsPage {
  final List<AppCard> items;
  final int offset;
  final int limit;

  /// How many entries the server sent for this page, read or not.
  ///
  /// Paging counts these and not [items]: a page of [limit] with one entry
  /// that would not read is still a full page, and the next one starts after
  /// all of it. Counting what read ended the list at the first bad app.
  final int seen;

  const AppsPage({
    required this.items,
    required this.offset,
    required this.limit,
    required this.seen,
  });

  bool get hasMore => seen >= limit;
  int get nextOffset => offset + seen;
}

enum CatalogFamily {
  apps(
    v1Root: 'application',
    serverName: 'application',
    usesDevice: true,
    installsAsApp: true,
    listScreenshots: true,
  ),
  animations(
    v1Root: 'animations',
    serverName: 'animation',
    usesDevice: false,
    previewCards: true,
  ),
  menuStyles(
    v1Root: 'menustyles',
    serverName: 'menustyle',
    usesDevice: true,
    previewCards: true,
  ),

  /// Command-line apps: built and installed like any other app, but what they
  /// draw is a terminal, so no two screenshots would ever line up in a list.
  cli(v1Root: 'cli', serverName: 'cli', usesDevice: true, installsAsApp: true);

  final String v1Root;
  final String serverName;
  final bool usesDevice;

  /// A .fap the install engine writes and the manifests track.
  final bool installsAsApp;

  /// Cards are the item's screen: an animation frame or a menu style preview.
  final bool previewCards;

  /// List cards carry the screenshot strip.
  final bool listScreenshots;

  const CatalogFamily({
    required this.v1Root,
    required this.serverName,
    required this.usesDevice,
    this.installsAsApp = false,
    this.previewCards = false,
    this.listScreenshots = false,
  });

  static CatalogFamily? byServerName(String? name) {
    for (final family in values) {
      if (family.serverName == name) return family;
    }
    return null;
  }
}

/// A v1 build download for a version the catalog no longer has: replaced by
/// a newer one since its card was read. What the catalog has now is in its
/// card, read again. v0 never says this: the official app fails on any 404,
/// and so does v0 here.
class CatalogVersionGoneException implements Exception {
  CatalogVersionGoneException(this.versionId, this.cause);

  final String versionId;

  /// The 404 that said so, as the server worded it: the error an install
  /// fails with when nothing took the version's place. A body this app does
  /// not know - a proxy's, an empty one - reads as gone too, and this is
  /// what is left of it.
  final AppHttpException cause;

  @override
  String toString() => 'CatalogVersionGoneException($versionId, $cause)';
}

/// Whether the body of a 404 from a v1 build download says the version is
/// there without a build for what was asked: a build status,
/// `{"detail": {"status": "never"}}`. Any other is a version that is gone,
/// "Version not found".
bool saysNoBuild(String? body) {
  Object? detail;
  try {
    final decoded = body == null ? null : jsonDecode(body);
    detail = decoded is Map ? decoded['detail'] : null;
  } on FormatException {
    return false;
  }
  return detail is Map && detail['status'] is String;
}

class CatalogNeedsV1Exception implements Exception {
  CatalogNeedsV1Exception(
    this.server, {
    this.sort,
    this.family,
    this.search = false,
  });

  final String server;
  final AppsSort? sort;
  final CatalogFamily? family;
  final bool search;

  @override
  String toString() =>
      'CatalogNeedsV1Exception(${search ? 'search' : family?.name ?? sort?.name} '
      'needs /api/v1, $server)';
}

enum CatalogBuildHashFault { missing, malformed, mismatch }

class CatalogBuildHashException implements Exception {
  const CatalogBuildHashException(this.fault, this.url);

  final CatalogBuildHashFault fault;
  final String url;
}

class CatalogSearch {
  final String query;
  final List<AppCard> items;
  final Map<CatalogFamily, int> totals;
  final List<AuthorSummary> authors;

  const CatalogSearch({
    required this.query,
    required this.items,
    required this.totals,
    required this.authors,
  });

  List<AppCard> itemsOf(CatalogFamily family) => [
    for (final item in items)
      if (CatalogFamily.byServerName(item.family) == family) item,
  ];

  /// Whether a section would show: an author, or an item [itemsOf] would
  /// list under some family. One that names no family the app knows is in
  /// none of them. A single scan, where asking [itemsOf] for each family
  /// built up to four lists to look at their length.
  bool get hasResults =>
      authors.isNotEmpty ||
      items.any((item) => CatalogFamily.byServerName(item.family) != null);
}

class AppsCatalogException implements Exception {
  final int statusCode;
  final String url;
  final String? body;

  AppsCatalogException(this.statusCode, this.url, [this.body]);

  @override
  String toString() =>
      'AppsCatalogException($statusCode, $url${body == null ? '' : ', $body'})';
}

/// Decodes a catalogue list entry by entry, keeping what reads.
///
/// One bad field in one entry used to cost the whole list: `whereType` filters
/// out what is not an object and does nothing about what is inside one, and
/// `.toList()` forces the lazy `.map` so the throw arrives anyway. A page of
/// apps, up to five hundred of them by uid, or the entire SDK list - which the
/// catalogue context turns into a disabled screen. #138.
///
/// The models cast their fields, and rewriting them to read field by field is
/// a larger change than this. Catching per entry bounds the loss to the entry
/// meanwhile, which is the part a user sees.
///
/// What was dropped is said once for the list. One line per app is a log
/// nobody reads, and a feed whose shape has changed drops every one of them.
/// The line names the first few - index, id if it has one, and why - so a
/// report says which app and what about it.
///
/// [seen] is the length of [body]: a page is full by what the server sent,
/// not by what read, or one bad entry ends the list.
({List<T> items, int seen, int skipped}) readEach<T>(
  List<dynamic> body,
  T Function(Map<String, dynamic> json) read,
  String what,
) {
  final out = <T>[];
  final named = <String>[];
  var dropped = 0;
  void drop(int index, Object? raw, Object error) {
    dropped++;
    if (named.length < _namedDrops) {
      final id = raw is Map ? (raw['id'] ?? raw['_id'] ?? raw['alias']) : null;
      named.add('#$index${id == null ? '' : ' ($id)'}: $error');
    }
  }

  for (var i = 0; i < body.length; i++) {
    final raw = body[i];
    if (raw is! Map<String, dynamic>) {
      drop(i, raw, 'not an object');
      continue;
    }
    try {
      out.add(read(raw));
    } catch (e) {
      drop(i, raw, e);
    }
  }
  if (dropped > 0) {
    final more = dropped > named.length ? '; …' : '';
    LogService.warn(
      '[Catalog] dropped $dropped of ${body.length} $what: '
      '${named.join('; ')}$more',
    );
  }
  return (
    items: List<T>.unmodifiable(out),
    seen: body.length,
    skipped: dropped,
  );
}

const _namedDrops = 5;

/// Captures the server and device filters for a request, so a settings change
/// cannot redirect a retry or the next chunk of an in-flight lookup.
abstract class _CatalogProtocol {
  _CatalogProtocol({
    required this.server,
    required this.userAgent,
    this.api,
    this.target,
    this.unfiltered = false,
    this.signingKeys,
  });
  final String server;
  final String userAgent;
  final String? api;
  final String? target;
  bool unfiltered;

  /// What a signed file is checked against; null is [kCatalogSigningKeys].
  final Map<String, String>? signingKeys;
  String get version;

  Map<String, String> _apiParams() =>
      !unfiltered && api != null && target != null
      ? {'api': api!, 'target': target!}
      : const {};

  Uri _uri(String path, Map<String, String> query) =>
      Uri.parse('$server/api/$version$path')
          .replace(queryParameters: query.isEmpty ? null : query);

  Future<dynamic> _getJson(Uri uri, {Duration? ttl}) {
    final headers = {io.HttpHeaders.userAgentHeader: userAgent};
    return ttl == null
        ? AppHttp.getJson(uri, headers: headers)
        : AppHttp.getJsonCached(uri, ttl: ttl, headers: headers);
  }

  /// The file at [uri] once its signature holds, and the headers it came
  /// with.
  Future<({Uint8List bytes, Map<String, String> headers})> _signed(
    Uri uri, {
    void Function(int receivedBytes, int? totalBytes)? onProgress,
  }) async {
    final response = await AppHttp.getBytesWithHeaders(
      uri,
      headers: {io.HttpHeaders.userAgentHeader: userAgent},
      onProgress: onProgress,
    );
    return (
      bytes: await verifySignedArtifact(uri, response, keys: signingKeys),
      headers: response.headers,
    );
  }

  Future<Uint8List> _signedBytes(
    Uri uri, {
    void Function(int receivedBytes, int? totalBytes)? onProgress,
  }) async => (await _signed(uri, onProgress: onProgress)).bytes;
}

/// One stable API reference for the backend's registries and install queue.
/// Official speaks v0; a community/custom origin speaks the [protocol]
/// chosen.
class AppsCatalogApi {
  static const officialServer = CatalogServer.official;
  static const defaultServer = CatalogServer.defaultServer;

  AppsCatalogApi({
    String server = defaultServer,
    this._protocol = CatalogProtocol.v1,
    this.userAgent = AppHttp.userAgent,
    this.api,
    this.target,
    this.signingKeys,
  }) : _server = CatalogServer.normalize(server);

  String _server;
  String get server => _server;
  set server(String value) {
    final next = CatalogServer.normalize(value);
    if (next == _server) return;
    _server = next;
    unfiltered = false;
  }

  CatalogProtocol _protocol;

  /// What is spoken to [server]: the one chosen, except to Official, which
  /// has v0 only.
  CatalogProtocol get protocol =>
      server == officialServer ? CatalogProtocol.v0 : _protocol;
  // What was read from the catalog spoken to before is dropped where the
  // switch is made (CatalogContext.setProtocol), and only when [endpoint]
  // changes: to Official it does not, and nothing is resolved again there.
  set protocol(CatalogProtocol value) => _protocol = value;

  /// Where requests go: the server and the protocol spoken to it. A switch
  /// of either is a different catalog, and what was read from the last one
  /// is dropped by comparing this.
  String get endpoint => '$server/api/${protocol.name}';

  final String userAgent;
  String? api;
  String? target;
  bool unfiltered = false;

  /// The keys a signed artifact is checked against in place of the ones this
  /// build was given ([kCatalogSigningKeys]), which a test cannot set. Null in
  /// the app.
  @visibleForTesting
  final Map<String, String>? signingKeys;

  bool get hasV1 => protocol == CatalogProtocol.v1;

  /// The orders this catalog's server sorts by. Archivarius (v0) has the
  /// dates only; name and popularity are v1's. A list is asked only in one
  /// of these, and offered only these.
  Set<AppsSort> get sorts => switch (protocol) {
    CatalogProtocol.v0 => const {
      AppsSort.newUpdates,
      AppsSort.oldUpdates,
      AppsSort.newReleases,
      AppsSort.oldReleases,
    },
    CatalogProtocol.v1 => AppsSort.values.toSet(),
  };

  /// Whether the catalog has sections to switch between: v0 has the apps
  /// only, so one section and no tabs.
  bool get hasSections => switch (protocol) {
    CatalogProtocol.v0 => false,
    CatalogProtocol.v1 => true,
  };

  CatalogV0Api get _v0 => CatalogV0Api(
    server: server,
    userAgent: userAgent,
    api: api,
    target: target,
    unfiltered: unfiltered,
  );
  CatalogV1Api get _v1 {
    if (!hasV1) throw CatalogNeedsV1Exception(server);
    return CatalogV1Api(
      server: server,
      userAgent: userAgent,
      api: api,
      target: target,
      unfiltered: unfiltered,
      signingKeys: signingKeys,
    );
  }

  Future<T> _official<T>(Future<T> Function(CatalogV0Api api) request) async {
    final client = _v0;
    final result = await request(client);
    if (client.server == server) unfiltered = client.unfiltered;
    return result;
  }

  Future<List<AppSdk>> fetchSdks() =>
      hasV1 ? _v1.fetchSdks() : _official((api) => api.fetchSdks());

  Future<List<AppCategory>> fetchCategories({
    int limit = 500,
    CatalogFamily family = CatalogFamily.apps,
  }) async {
    if (hasV1) return _v1.fetchCategories(family: family);
    if (family != CatalogFamily.apps) {
      throw CatalogNeedsV1Exception(server, family: family);
    }
    return _official((api) => api.fetchCategories(limit: limit));
  }

  Future<AppsPage> fetchApps({
    int offset = 0,
    int limit = 48,
    AppsSort sortBy = AppsSort.newUpdates,
    String? categoryId,
    String? query,
    bool? isLatestReleaseVersion,
    bool? hasVersion,
    CatalogFamily family = CatalogFamily.apps,
    String? authorId,
  }) async {
    if (hasV1) {
      return _v1.fetchApps(
        offset: offset,
        limit: limit,
        sortBy: sortBy,
        categoryId: categoryId,
        query: query,
        family: family,
        authorId: authorId,
      );
    }
    if (family != CatalogFamily.apps ||
        !sorts.contains(sortBy) ||
        authorId != null) {
      throw CatalogNeedsV1Exception(server, family: family, sort: sortBy);
    }
    return _official(
      (api) => api.fetchApps(
        offset: offset,
        limit: limit,
        sortBy: sortBy,
        categoryId: categoryId,
        query: query,
        isLatestReleaseVersion: isLatestReleaseVersion,
        hasVersion: hasVersion,
      ),
    );
  }

  /// Whether this catalog has [family] at all: Archivarius has the apps
  /// only.
  bool serves(CatalogFamily family) => hasV1 || family == CatalogFamily.apps;

  /// What a device has installed, looked up under [family]'s own root: an
  /// entry is found only in its family.
  Future<List<AppCard>> fetchAppsByUids(
    List<String> uids, {
    AppsSort sortBy = AppsSort.newUpdates,
    CatalogFamily family = CatalogFamily.apps,
  }) async {
    if (!serves(family)) return const [];
    if (hasV1) return _v1.fetchAppsByUids(uids, family: family);
    return _official((api) => api.fetchAppsByUids(uids, sortBy: sortBy));
  }

  Future<AppDetail> fetchApp(
    String idOrAlias, {
    bool? isLatestReleaseVersion,
    CatalogFamily family = CatalogFamily.apps,
    String? app,
  }) async {
    if (hasV1) return _v1.fetchApp(idOrAlias, family: family, app: app);
    if (family != CatalogFamily.apps) {
      throw CatalogNeedsV1Exception(server, family: family);
    }
    return _official(
      (api) => api.fetchApp(
        idOrAlias,
        isLatestReleaseVersion: isLatestReleaseVersion,
      ),
    );
  }

  /// The card as the catalog has it now, not the copy kept for five minutes:
  /// what took the place of a version a build download said is gone. Only v1
  /// says that ([CatalogVersionGoneException]), so only v1 is asked.
  Future<AppDetail> fetchReplacement(
    String idOrAlias, {
    required CatalogFamily family,
    String? app,
  }) => _v1.fetchApp(idOrAlias, family: family, app: app, fresh: true);

  Future<CatalogSearch> search(String query, {int limit = 36}) async =>
      _v1.search(query, limit: limit);
  Future<CatalogSearch> fetchNewFeed({int limit = 36}) async =>
      _v1.fetchNewFeed(limit: limit);
  Future<List<AuthorSummary>> fetchAuthors({
    String? query,
    int offset = 0,
    int limit = 48,
  }) async => _v1.fetchAuthors(query: query, offset: offset, limit: limit);
  Future<AuthorSummary> fetchAuthor(String id) async => _v1.fetchAuthor(id);

  Uri buildDownloadUri(
    String versionId, {
    required String api,
    String target = 'f7',
    CatalogFamily family = CatalogFamily.apps,
  }) {
    if (hasV1) {
      return _v1.buildDownloadUri(
        versionId,
        api: api,
        target: target,
        family: family,
      );
    }
    return _v0.buildDownloadUri(versionId, target: target, api: api);
  }

  /// The file and, from our servers, the API it was built for; the official
  /// catalog does not say. A 404 is an [AppHttpException]; on v1, one for a
  /// version the catalog has replaced since is [CatalogVersionGoneException].
  Future<BuiltFile> fetchFapBuild(
    String versionId, {
    void Function(int receivedBytes, int? totalBytes)? onProgress,
    String? apiOverride,
    String? expectedFapHash,
    CatalogFamily family = CatalogFamily.apps,
  }) async => hasV1
      ? _v1.fetchBuild(
          versionId,
          family: family,
          onProgress: onProgress,
          apiOverride: apiOverride,
        )
      : _v0.fetchFapBuild(
          versionId,
          onProgress: onProgress,
          apiOverride: apiOverride,
          expectedFapHash: expectedFapHash,
        );

  /// As [fetchFapBuild], for a menu style.
  Future<BuiltFile> fetchMenuStyleBuild(
    String versionId, {
    void Function(int receivedBytes, int? totalBytes)? onProgress,
    String? apiOverride,
  }) => _v1.fetchBuild(
    versionId,
    family: CatalogFamily.menuStyles,
    onProgress: onProgress,
    apiOverride: apiOverride,
  );

  /// Whether what this catalog serves is built for a development firmware,
  /// which an installed app's `.fim` records as DevCatalog. Over v1 the
  /// server says so in its status, and one that does not is an error; over
  /// v0 it is never asked and counts as a release one.
  Future<bool> fetchDevCatalog() async => hasV1 ? _v1.fetchDevCatalog() : false;

  Future<InstallPlan> fetchAnimationPlan(String versionId) async =>
      _v1.fetchAnimationPlan(versionId);
  Future<Uint8List> fetchPlanFile(String uri) async =>
      _v1._signedBytes(Uri.parse(uri));
  Future<Uint8List> fetchAnimationFile(String versionId, String name) async =>
      _v1.fetchAnimationFile(versionId, name);

  Uri sourceBundleUri(
    String versionId, {
    CatalogFamily family = CatalogFamily.apps,
  }) => hasV1
      ? _v1.sourceBundleUri(versionId, family: family)
      : _v0.sourceBundleUri(versionId);
  Future<List<int>> fetchSourceBundle(
    String versionId, {
    void Function(int receivedBytes, int? totalBytes)? onProgress,
    CatalogFamily family = CatalogFamily.apps,
  }) => hasV1
      ? _v1._signedBytes(
          _v1.sourceBundleUri(versionId, family: family),
          onProgress: onProgress,
        )
      : _v0.fetchSourceBundle(versionId, onProgress: onProgress);
}
