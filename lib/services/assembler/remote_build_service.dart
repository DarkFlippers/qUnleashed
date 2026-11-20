import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:shared_preferences/shared_preferences.dart';

import '../http/app_http.dart';
import '../logging.dart';
import '../settings/persist.dart';
import '../localization/l10n.dart';
import 'built_file.dart';

/// The builder address is public; only the signing key is a secret, so the
/// server-build UI is always available and a build without a key fails loudly
/// instead of the whole feature disappearing from the app.
const String kRemoteBuildServerUrl = String.fromEnvironment(
  'QU_BUILD_SERVER_URL',
  defaultValue: 'https://flibler.aperturefox.ru',
);
const String kRemoteBuildServerKey = String.fromEnvironment(
  'QU_BUILD_SERVER_KEY',
);

class RemoteBuildException implements Exception {
  RemoteBuildException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The caller stopped waiting for the build. A job that was still queued is
/// dropped on the server as well; one that already started keeps building
/// there and holds this client's slot until it finishes.
class RemoteBuildCancelledException implements Exception {
  const RemoteBuildCancelledException();

  @override
  String toString() => l10n.remoteBuildCancelled;
}

enum RemoteBuildPhase { queued, building, download }

enum _RemoteCall { status, submit, poll, artifact }

class RemoteServerStatus {
  const RemoteServerStatus({
    required this.version,
    required this.queueLength,
    required this.sdkVersions,
  });

  final String version;
  final int queueLength;
  final List<String> sdkVersions;
}

class RemoteBuildService {
  RemoteBuildService._()
    : serverUrl = kRemoteBuildServerUrl,
      sharedKey = kRemoteBuildServerKey,
      signingKeys = null;

  RemoteBuildService.test({
    required this.serverUrl,
    required this.sharedKey,
    this.pollInterval = Duration.zero,
    this._clientId,
    this.signingKeys,
  });

  static final RemoteBuildService instance = RemoteBuildService._();

  static const String userAgent = 'qUnleashed';
  static const String _clientIdPrefsKey = 'remote_build_client_id';

  final String serverUrl;
  final String sharedKey;

  /// What a built file is checked against; null is the keys this build was
  /// given (`kCatalogSigningKeys`), which a test cannot set.
  final Map<String, String>? signingKeys;

  Duration pollInterval = const Duration(seconds: 2);
  Duration timeout = const Duration(minutes: 20);

  /// The address is baked in, so the server UI is always reachable; only a
  /// build needs the signing key.
  bool get canBuild => serverUrl.isNotEmpty && sharedKey.isNotEmpty;

  String? _activeAlias;
  String? _clientId;

  bool get busy => _activeAlias != null;
  String? get activeAlias => _activeAlias;

  static String sign({
    required String secret,
    required int timestamp,
    required String method,
    required String path,
    required List<int> body,
    required String clientId,
  }) {
    final bodyHash = sha256.convert(body).toString();
    final message =
        '$timestamp\n${method.toUpperCase()}\n$path\n$bodyHash\n$clientId';
    return Hmac(
      sha256,
      utf8.encode(secret),
    ).convert(utf8.encode(message)).toString();
  }

  /// The server status endpoint needs no signature, so the settings page can
  /// show whether the builder is alive before any app is installed.
  Future<RemoteServerStatus> serverStatus() async {
    if (serverUrl.isEmpty) {
      throw RemoteBuildException(l10n.remoteNotConfigured);
    }
    final response = await AppHttp.get(
      _endpoint('/api/v1/status'),
      headers: {io.HttpHeaders.userAgentHeader: userAgent},
    );
    final text = await response.transform(utf8.decoder).join();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw RemoteBuildException(
        _serverError(response.statusCode, text, _RemoteCall.status),
      );
    }
    final body = _decodeObject(text);
    final sdks = (body['sdk'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .where((entry) => entry['deployed'] == true)
        .map(
          (entry) => '${entry['version'] ?? '—'} · ${entry['target'] ?? '—'}',
        )
        .toList();
    return RemoteServerStatus(
      version: body['version'] as String? ?? '—',
      queueLength: (body['queue_length'] as num?)?.toInt() ?? 0,
      sdkVersions: sdks,
    );
  }

  Future<BuiltFile> build({
    required String bundleUrl,
    required String alias,
    required String target,
    String? api,
    String? uid,
    String? versionUid,
    String channel = 'release',
    String? indexUrl,
    void Function(RemoteBuildPhase phase, double progress)? onPhase,
    bool Function()? isCancelled,
  }) async {
    if (!canBuild) {
      throw RemoteBuildException(l10n.remoteNoSigningKey);
    }
    final active = _activeAlias;
    if (active != null) {
      throw RemoteBuildException(l10n.remoteBusyWithApp(active));
    }
    _activeAlias = alias;
    try {
      final clientId = await ensureClientId();
      var status = await _postJson('/api/v1/builds', clientId, {
        'bundle_url': bundleUrl,
        'alias': alias,
        'target': target,
        if (api != null && api.isNotEmpty) 'api': api,
        'channel': channel,
        if (indexUrl != null && indexUrl.isNotEmpty) 'index_url': indexUrl,
        if (uid != null && uid.isNotEmpty) 'uid': uid,
        if (versionUid != null && versionUid.isNotEmpty)
          'version_uid': versionUid,
      });
      final id = status['id'] as String? ?? '';
      if (id.isEmpty) {
        throw RemoteBuildException(l10n.remoteNoJobId);
      }
      final deadline = DateTime.now().add(timeout);
      while (true) {
        if (isCancelled?.call() ?? false) {
          await _cancelJob(id, clientId);
          throw const RemoteBuildCancelledException();
        }
        switch (status['status'] as String? ?? '') {
          case 'ready':
            return await _downloadArtifact(id, clientId, onPhase);
          case 'failed':
            throw RemoteBuildException(
              (status['error'] as String?)?.trim().isNotEmpty == true
                  ? l10n.remoteBuildFailedWith('${status['error']}')
                  : l10n.remoteBuildFailed,
            );
          case 'queued':
            onPhase?.call(RemoteBuildPhase.queued, 0);
          case 'building':
            onPhase?.call(RemoteBuildPhase.building, 0);
          default:
            throw RemoteBuildException(
              l10n.remoteUnknownStatus('${status['status']}'),
            );
        }
        if (DateTime.now().isAfter(deadline)) {
          throw RemoteBuildException(l10n.remoteTimedOut);
        }
        await Future<void>.delayed(pollInterval);
        status = await _getJson('/api/v1/builds/$id', clientId);
      }
    } finally {
      _activeAlias = null;
    }
  }

  /// The file, and the API of the tree it was built in, which the server
  /// sends with it as with every built file it hands out.
  ///
  /// The request's HMAC only proves to the server who is asking; the file is
  /// held to the catalog's signature like any other before it can reach the
  /// Flipper. A refusal is an `ArtifactSignatureException` and is not wrapped,
  /// so the install says which refusal it was.
  Future<BuiltFile> _downloadArtifact(
    String id,
    String clientId,
    void Function(RemoteBuildPhase phase, double progress)? onPhase,
  ) async {
    final path = '/api/v1/builds/$id/artifact';
    onPhase?.call(RemoteBuildPhase.download, 0);
    final uri = _endpoint(path);
    final HttpBytes response;
    try {
      response = await AppHttp.getBytesWithHeaders(
        uri,
        headers: _signedHeaders('GET', path, const [], clientId),
        onProgress: (received, total) {
          if (total == null || total <= 0) return;
          onPhase?.call(RemoteBuildPhase.download, received / total);
        },
      );
    } on AppHttpException catch (e) {
      throw RemoteBuildException(
        _serverError(e.statusCode, e.body ?? '', _RemoteCall.artifact),
      );
    }
    if (response.bytes.isEmpty) {
      throw RemoteBuildException(l10n.remoteEmptyArtifact);
    }
    final built = await BuiltFile.fromSignedResponse(
      uri,
      response,
      keys: signingKeys,
    );
    if (built.buildApi == null) {
      throw RemoteBuildException(l10n.remoteNoBuildApi);
    }
    return built;
  }

  /// Best effort: the server drops the job only while it is still queued, a
  /// 409 means the build had already started and nothing can stop it there.
  Future<void> _cancelJob(String id, String clientId) async {
    final path = '/api/v1/builds/$id';
    try {
      final request = await AppHttp.client.deleteUrl(_endpoint(path));
      _signedHeaders(
        'DELETE',
        path,
        const [],
        clientId,
      ).forEach(request.headers.set);
      final response = await request.close();
      await response.drain<void>();
    } catch (e) {
      // The build carries on at the other end. Nothing here is waiting on the
      // cancel - it is sent as the caller walks away - so what is lost is the
      // only trace that a job is still running on a server nobody is watching.
      LogService.warn('[RemoteBuild] could not cancel $id: $e');
    }
  }

  Future<Map<String, dynamic>> _postJson(
    String path,
    String clientId,
    Map<String, dynamic> body,
  ) async {
    final bytes = utf8.encode(jsonEncode(body));
    final request = await AppHttp.client.postUrl(_endpoint(path));
    request.headers.set(io.HttpHeaders.contentTypeHeader, 'application/json');
    _signedHeaders('POST', path, bytes, clientId).forEach(request.headers.set);
    request.add(bytes);
    final response = await request.close();
    final text = await response.transform(utf8.decoder).join();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw RemoteBuildException(
        _serverError(response.statusCode, text, _RemoteCall.submit),
      );
    }
    return _decodeObject(text);
  }

  Future<Map<String, dynamic>> _getJson(String path, String clientId) async {
    final response = await AppHttp.get(
      _endpoint(path),
      headers: _signedHeaders('GET', path, const [], clientId),
    );
    final text = await response.transform(utf8.decoder).join();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw RemoteBuildException(
        _serverError(response.statusCode, text, _RemoteCall.poll),
      );
    }
    return _decodeObject(text);
  }

  Map<String, dynamic> _decodeObject(String text) {
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map<String, dynamic>) return decoded;
      // Read, and not what was asked for. A different shape from a server
      // that has moved on is not the same fault as a proxy's error page, and
      // the message the user gets cannot tell them apart.
      LogService.warn(
        '[RemoteBuild] unreadable response: expected an object, '
        'got ${decoded.runtimeType}',
      );
    } catch (e) {
      // The user is told: the throw below is a surface. What was missing is
      // why - a proxy's HTML error page and a server that changed its shape
      // read identically from the message alone.
      LogService.warn('[RemoteBuild] unreadable response: $e');
    }
    throw RemoteBuildException(l10n.remoteUnexpectedResponse);
  }

  String _serverError(int statusCode, String body, _RemoteCall call) {
    String detail = '';
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) {
        detail = decoded['detail'] as String? ?? '';
      }
    } catch (e) {
      // The status code still answers the user. This is the server's own
      // account of the refusal, and losing it turns "why did the build fail"
      // into a guess - once per failed request, so it cannot flood.
      LogService.warn('[RemoteBuild] error body unreadable: $e');
    }
    return switch (statusCode) {
      400 =>
        detail.isNotEmpty
            ? l10n.remoteRejectedWith(detail)
            : l10n.remoteRejected,
      401 || 403 => l10n.remoteBadSignature,
      404 when call == _RemoteCall.submit => l10n.remoteBundleNotFound,
      404 => l10n.remoteJobNotFound,
      409 when call == _RemoteCall.artifact => l10n.remoteArtifactNotReady,
      409 => l10n.remoteBusyOther,
      410 => l10n.remoteArtifactExpired,
      429 => l10n.remoteQueueFull,
      502 => l10n.remoteBundleHostUnavailable,
      504 => l10n.remoteBundleHostTimeout,
      _ =>
        detail.isNotEmpty
            ? l10n.remoteServerErrorWith(detail)
            : l10n.remoteServerErrorCode(statusCode),
    };
  }

  Uri _endpoint(String path) {
    final base = Uri.parse(serverUrl);
    final basePath = base.path.endsWith('/')
        ? base.path.substring(0, base.path.length - 1)
        : base.path;
    return base.replace(path: '$basePath$path', queryParameters: null);
  }

  Map<String, String> _signedHeaders(
    String method,
    String path,
    List<int> body,
    String clientId,
  ) {
    final now = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
    return {
      io.HttpHeaders.userAgentHeader: userAgent,
      'X-QU-Client': clientId,
      'X-QU-Time': '$now',
      'X-QU-Sign': sign(
        secret: sharedKey,
        timestamp: now,
        method: method,
        path: path,
        body: body,
        clientId: clientId,
      ),
    };
  }

  /// The id that identifies this install to the build server, remembered
  /// across launches when the store will take it.
  ///
  /// Every step is best effort, and the whole function is on the path that
  /// signs every remote build request: `build()` has no catch, so anything
  /// thrown here reached the user as the stated reason their firmware build
  /// failed - an error about preferences. Reading was the likelier of the two
  /// to throw and was the one left unguarded, because `getInstance` is what a
  /// store that will not open fails at.
  ///
  /// Not [persistSetting], for the same reason `KnownDevices` is not: the
  /// level is the site's own call and that function fixes it at warn. Nothing
  /// is lost when this write does not land - the id is returned either way
  /// and serves the session - so there is nothing for anyone to do about it,
  /// which is `caught` rather than a warning somebody should look at. The
  /// reason is carried out to one call for the same reason that function
  /// does it: the line's one literal has one home.
  ///
  /// `Random.secure()` is the one step outside the guard. It throws only
  /// where the platform has no secure source at all, which none of the six
  /// targets is, and a build signed with a predictable id is not a better
  /// answer than failing.
  ///
  /// Public only so a test can reach it: every test that gets as far as
  /// `build()` passes `clientId:`, so nothing exercised the path below until
  /// this stopped being private. `build()` calls it from the same library,
  /// where `@visibleForTesting` does not complain.
  @visibleForTesting
  Future<String> ensureClientId() async {
    final existing = _clientId;
    if (existing != null && existing.isNotEmpty) return existing;

    final random = Random.secure();
    final fresh = List.generate(
      16,
      (_) => random.nextInt(256),
    ).map((b) => b.toRadixString(16).padLeft(2, '0')).join();

    String? reason;
    try {
      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getString(_clientIdPrefsKey);
      if (stored != null && stored.isNotEmpty) return _clientId = stored;
      if (!await prefs.setString(_clientIdPrefsKey, fresh)) {
        // The same words `persistSetting` and `KnownDevices` use, so one
        // grep finds every store that declined a write.
        reason = 'the store refused the write';
      }
    } catch (e, st) {
      reason = LogService.describe(e, st);
    }
    if (reason != null) {
      LogService.caught(
        '[RemoteBuild] the client id was not remembered: $reason; '
        'this session uses a fresh one',
      );
    }
    return _clientId = fresh;
  }
}
