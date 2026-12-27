import '../../../services/localization/l10n.dart';
import 'api_version.dart';
import 'info.dart';

/// Why a `.fap` would be refused by the firmware loader, mirroring
/// `flipper_application_validate_manifest()` in
/// `lib/flipper_application/flipper_application.c`.
enum FapVerdict {
  ok,
  unreadable,
  invalidManifest,
  targetMismatch,
  apiTooOld,
  apiTooNew,
  unknown,
}

class FapCompat {
  const FapCompat(this.verdict, {this.appApi, this.deviceApi});

  final FapVerdict verdict;
  final String? appApi;
  final String? deviceApi;

  bool get isBlocking =>
      verdict != FapVerdict.ok && verdict != FapVerdict.unknown;

  /// Whether the app is sound and was built for another firmware or another
  /// Flipper, so that a build for this one would run.
  bool get isForOtherFirmware => switch (verdict) {
    FapVerdict.targetMismatch ||
    FapVerdict.apiTooOld ||
    FapVerdict.apiTooNew => true,
    FapVerdict.ok ||
    FapVerdict.unreadable ||
    FapVerdict.invalidManifest ||
    FapVerdict.unknown => false,
  };

  String get badge => switch (verdict) {
    FapVerdict.ok => '',
    FapVerdict.unknown => '',
    FapVerdict.unreadable => l10n.fapBadgeBroken,
    FapVerdict.invalidManifest => l10n.fapBadgeBroken,
    FapVerdict.targetMismatch => l10n.fapBadgeHardware,
    FapVerdict.apiTooOld => l10n.fapBadgeOldApi,
    FapVerdict.apiTooNew => l10n.fapBadgeNewApi,
  };

  String get message => switch (verdict) {
    FapVerdict.ok => l10n.fapCompatOk,
    FapVerdict.unknown => l10n.fapCompatUnknown,
    FapVerdict.unreadable => l10n.fapCompatUnreadable,
    FapVerdict.invalidManifest => l10n.fapCompatInvalidManifest,
    FapVerdict.targetMismatch => l10n.fapCompatTargetMismatch,
    FapVerdict.apiTooOld => l10n.fapCompatApiTooOld('$appApi', '$deviceApi'),
    FapVerdict.apiTooNew => l10n.fapCompatApiTooNew('$appApi', '$deviceApi'),
  };
}

FapCompat evaluateFap(
  FapInfo? info, {
  String? deviceApi,
  String? deviceTarget,
}) {
  if (info == null) return const FapCompat(FapVerdict.unreadable);

  final manifest = info.manifest;
  if (manifest == null || !manifest.isValid) {
    return FapCompat(FapVerdict.invalidManifest, appApi: manifest?.api);
  }

  if (deviceTarget != null &&
      deviceTarget.isNotEmpty &&
      deviceTarget != manifest.target) {
    return FapCompat(FapVerdict.targetMismatch, appApi: manifest.api);
  }

  return evaluateApi(manifest.api, deviceApi: deviceApi);
}

/// The half of [evaluateFap] that needs no file, only the API it was built for.
/// So it cannot tell an app for other hardware.
FapCompat evaluateApi(String? appApi, {String? deviceApi}) {
  final app = parseApi(appApi);
  final device = parseApi(deviceApi);
  if (app == null || device == null) {
    return FapCompat(FapVerdict.unknown, appApi: appApi);
  }
  final verdict = app.$1 < device.$1
      ? FapVerdict.apiTooOld
      : app.$1 > device.$1
      ? FapVerdict.apiTooNew
      : FapVerdict.ok;
  return FapCompat(verdict, appApi: appApi, deviceApi: deviceApi);
}
