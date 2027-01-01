import '../../../services/localization/l10n.dart';

import 'dart:io' as io;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../../../components/config.dart';
import '../../../services/http/app_http.dart';
import 'directory.dart';
import 'install_failure.dart';

abstract class FirmwareSource {
  Future<String> resolveArchive(
    String tmpDir,
    void Function(double progress) onProgress,
  );

  bool get isRemote;
}

class RemoteFirmwareSource implements FirmwareSource {
  RemoteFirmwareSource({
    required this.entry,
    required this.channelId,
    this.target = 'f7',
    this.variant = UnleashedVariant.base,
  });

  final FirmwareEntry entry;
  final String channelId;
  final String target;
  final UnleashedVariant variant;

  @override
  bool get isRemote => true;

  @override
  Future<String> resolveArchive(
    String tmpDir,
    void Function(double progress) onProgress,
  ) async {
    final parser = parserForEntry(entry);
    await _reaching(
      Uri.parse(parser.directoryUrl),
      parser.get,
      isNetwork: isDirectoryNetworkFailure,
    );

    final version = parser.getLatestVersionById(channelId);
    if (version == null) {
      throw FirmwareSourceException(
        l10n.firmwareErrorNoVersion,
        InstallFailure.noBuild,
      );
    }

    final FirmwareFile? tgzFile = parser is UnleashedParser
        ? parser.getUpdatePackage(channelId, target: target, variant: variant)
        : version.updatePackageFor(target);
    if (tgzFile == null) {
      throw FirmwareSourceException(
        l10n.firmwareErrorNoPackage(target),
        InstallFailure.noBuild,
      );
    }

    final tgzPath = '$tmpDir/update.tgz';
    final url = Uri.parse(tgzFile.url);
    await _reaching(url, () => _download(url, tgzPath, onProgress));
    await _verifySha256(tgzPath, tgzFile.sha256);
    return tgzPath;
  }

  /// Runs [request], naming the server when the network is what failed it.
  ///
  /// Unleashed keeps its list of versions and its archives on different hosts,
  /// and a network can block one of them alone, so which one it was is worth
  /// saying. #687.
  static Future<void> _reaching(
    Uri uri,
    Future<Object?> Function() request, {
    bool Function(Object e) isNetwork = isNetworkFailure,
  }) async {
    try {
      await request();
    } catch (e, st) {
      if (!isNetwork(e)) rethrow;
      Error.throwWithStackTrace(FirmwareDownloadException(uri.host, e), st);
    }
  }

  // This archive gets flashed to the device; a truncated or tampered download
  // must never reach it. `null` is the one skip, and it means the build
  // publishes no checksum - a variant URL. Anything else is matched, including
  // a blank, which the feed reader does not let through and which would be a
  // bug rather than a permission to skip.
  static Future<void> _verifySha256(String path, String? expected) async {
    if (expected == null) return;
    final want = expected.trim().toLowerCase();
    final got = await compute(_fileSha256, path);
    if (got != want) {
      throw FirmwareSourceException(
        l10n.firmwareErrorChecksum,
        InstallFailure.badDownload,
      );
    }
  }

  static String _fileSha256(String path) =>
      sha256.convert(io.File(path).readAsBytesSync()).toString();

  static Future<void> _download(
    Uri url,
    String savePath,
    void Function(double progress) onProgress,
  ) async {
    await AppHttp.downloadToFile(
      url,
      savePath,
      onProgress: (received, total) {
        if (total != null && total > 0) onProgress(received / total);
      },
    );
    onProgress(1.0);
  }
}

class LocalFirmwareSource implements FirmwareSource {
  LocalFirmwareSource(this.path);

  final String path;

  @override
  bool get isRemote => false;

  @override
  Future<String> resolveArchive(
    String tmpDir,
    void Function(double progress) onProgress,
  ) async {
    if (!io.File(path).existsSync()) {
      throw FirmwareSourceException(
        l10n.firmwareErrorFileNotFound(path),
        InstallFailure.localFile,
      );
    }
    return path;
  }
}

/// The build, or the list it is looked up in, could not be fetched: the
/// network between the app and [host] failed, or blocks it.
class FirmwareDownloadException implements Exception {
  const FirmwareDownloadException(this.host, this.cause);

  final String host;
  final Object cause;

  @override
  String toString() => 'could not download from $host: $cause';
}

class FirmwareSourceException implements Exception {
  const FirmwareSourceException(this.message, this.failure);
  final String message;
  final InstallFailure failure;

  @override
  String toString() => message;
}
