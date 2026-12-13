import 'package:flipperlib/flipperlib.dart'
    show CommandStatus, FlipperRpcException;

import '../../../../services/assembler/remote_build_service.dart'
    show RemoteBuildException;
import '../../../../services/http/app_http.dart' show AppHttpException;
import '../../../../services/localization/l10n.dart';
import '../../../../services/signing/artifact_signature.dart';
import '../../data/catalog_api.dart'
    show
        AppsCatalogException,
        CatalogBuildHashException,
        CatalogBuildHashFault,
        CatalogNeedsV1Exception,
        CatalogVersionGoneException;

/// What a failed install tells the user. Every failure says something: the
/// engine records each one (InstallEngine.takeFailure), and one that ends
/// with the button back where it was and nothing said leaves the user to
/// guess.
String installFailureText(L10n s, Object failure) => switch (failure) {
  CatalogBuildHashException(:final fault) => switch (fault) {
    CatalogBuildHashFault.mismatch => s.appsErrorDownloadDamaged,
    CatalogBuildHashFault.missing ||
    CatalogBuildHashFault.malformed => s.appsErrorCatalogResponse,
  },
  ArtifactSignatureException(:final fault) => switch (fault) {
    ArtifactSignatureFault.unknownKey => s.appsSignatureUnknownKey,
    ArtifactSignatureFault.noKeysInBuild => s.appsSignatureNoKeysInBuild,
    ArtifactSignatureFault.notSigned => s.appsSignatureNotSigned,
    ArtifactSignatureFault.digestMismatch ||
    ArtifactSignatureFault.malformed ||
    ArtifactSignatureFault.invalid => s.appsSignatureRejected,
  },
  // The engine's own errors are StateErrors with a localized message.
  StateError(:final message) => message,
  RemoteBuildException(:final message) => message,
  CatalogVersionGoneException() => s.appsErrorVersionGone,
  CatalogNeedsV1Exception() => s.appsErrorNeedsV1,
  // By the status the firmware sent, not by the message.
  FlipperRpcException(status: CommandStatus.ERROR_STORAGE_NOT_READY) =>
    s.appsErrorStorageNotReady,
  FlipperRpcException(status: CommandStatus.ERROR_STORAGE_DENIED) =>
    s.appsErrorStorageDenied,
  FlipperRpcException(status: CommandStatus.ERROR_STORAGE_INTERNAL) =>
    s.appsErrorStorageInternal,
  FlipperRpcException(:final statusName, :final statusValue) =>
    s.appsErrorInstallFailed(statusName.isEmpty ? '$statusValue' : statusName),
  AppHttpException(:final statusCode) => s.appsErrorCatalogHttp(statusCode),
  AppsCatalogException() => s.appsErrorCatalogResponse,
  _ => s.appsErrorInstallFailed('$failure'),
};
