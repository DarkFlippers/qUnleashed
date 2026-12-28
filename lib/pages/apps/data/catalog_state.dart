import '../../../components/codec/fap/api_version.dart';
import 'models/card.dart';
import 'models/manifest.dart';

enum CatalogAppState { install, update, open }

CatalogAppState catalogAppState({
  required AppCard card,
  required AppManifest? manifest,
  required (int major, int minor)? targetSdk,
  bool ignoreSdkMismatch = false,
}) {
  if (manifest == null) return CatalogAppState.install;

  final cv = card.currentVersion;
  if (cv == null) return CatalogAppState.open;

  if (manifest.versionUid.isNotEmpty &&
      cv.id.isNotEmpty &&
      manifest.versionUid != cv.id) {
    return CatalogAppState.update;
  }

  // The same version, built for another API. Only a build that fits better is
  // an update: All-the-plugins is built for one API, and with a firmware behind
  // it every app from there would be offered again right after its install.
  final installed = ignoreSdkMismatch ? null : parseApi(manifest.sdkApi);
  final offered = parseApi(cv.currentBuild?.sdk?.api);
  if (installed != null &&
      offered != null &&
      targetSdk != null &&
      apiFit(offered, targetSdk) > apiFit(installed, targetSdk)) {
    return CatalogAppState.update;
  }

  return CatalogAppState.open;
}
