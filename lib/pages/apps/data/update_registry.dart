import 'dart:async';

import 'package:flipperlib/flipperlib.dart' hide File;
import 'package:flutter/foundation.dart';

import 'atp/atp_source.dart';
import 'catalog_context.dart';
import 'catalog_api.dart';
import 'catalog_mode.dart';
import 'catalog_state.dart';
import 'install_engine.dart';
import 'manifest_registry.dart';
import 'models/card.dart';
import 'models/manifest.dart';
import 'until.dart';
import '../../../services/guarded.dart';
import '../../../services/logging.dart';

@immutable
class AppUpdate {
  final String alias;
  final AppCard card;
  final AppManifest manifest;

  const AppUpdate({
    required this.alias,
    required this.card,
    required this.manifest,
  });

  String get name {
    final full = card.name;
    if (full.isNotEmpty) return full;
    final mf = manifest.fullName;
    return mf.isNotEmpty ? mf : alias;
  }

  String get installedApi => manifest.sdkApi;
}

class UpdateRegistry extends ChangeNotifier {
  UpdateRegistry({
    required this.client,
    required this.api,
    required this.manifests,
    required this.engine,
    required this.catalog,
  }) {
    manifests.addListener(_recompute);
    engine.addListener(_onEngineChanged);
    catalog.mode.addListener(_followMode);
  }

  final FlipperClient client;
  final AppsCatalogApi api;
  final ManifestRegistry manifests;
  final InstallEngine engine;
  final CatalogContext catalog;

  final Map<String, AppCard> _cardsByUid = {};

  /// What the last check was begun for, or null when there was none. The mode
  /// and the firmware API decide which versions the catalogue offers and which
  /// of the installed ones are outdated.
  ({DeviceToken flipper, CatalogMode mode, (int, int)? sdk})? _checkedFor;

  /// Kept with [_cardsByUid]: a dropped link resets it in [catalog], and the
  /// request for the cards can set it.
  bool _ignoreSdkMismatch = false;

  /// Whether a check was asked for and has not come to an end, because the link
  /// dropped or its answer was for something that is over.
  bool _owed = false;

  List<AppUpdate> _updates = const [];
  int get count => _updates.length;

  bool _failed = false;

  /// Whether the last check for updates did not finish.
  ///
  /// [count] is zero both when everything is current and when nothing could
  /// be checked, and the badge renders only above zero - so a failed check
  /// looks exactly like being up to date. #112.
  bool get failed => _failed;

  bool get loading => _loading;

  /// Whether [count] is an answer for the Flipper that is connected.
  ///
  /// Not the opposite of [failed], which is also false while nobody was asked
  /// and when only a part of the apps could be looked up.
  bool get checked => _loaded && manifests.loaded;

  AppCard? cardForUid(String uid) => uid.isEmpty ? null : _cardsByUid[uid];
  Set<String> get updatableAliases => _updates.map((u) => u.alias).toSet();

  bool _loading = false;
  bool _loaded = false;

  bool get isReady => client.isRpcReady;

  ({DeviceToken flipper, CatalogMode mode, (int, int)? sdk}) get _now => (
    flipper: client.deviceToken,
    mode: catalog.mode.value,
    sdk: catalog.targetSdk,
  );

  Future<void> ensureFresh() async {
    if (checked || _loading) return;
    await refresh();
  }

  /// Resolves the updates once it is known which catalogue to ask, as one
  /// background task: the installed set it asks about belongs to one Flipper,
  /// so the answer has to come back to that same one.
  Future<void> refresh({bool force = false}) async {
    if (_loading || !isReady) return;
    _loading = true;
    _loaded = false;
    _failed = false;
    notifyListeners();
    var asked = _now;
    var done = false;
    try {
      await catalog.settled();
      if (!isReady) return;
      asked = _now;
      if (asked.mode == CatalogMode.managerOnly) {
        _forget();
        _checkedFor = asked;
        done = true;
        return;
      }
      done = await client.runTask(
        FlipperRequestPriority.background,
        () => _refresh(asked.mode, force: force),
      );
    } finally {
      _loading = false;
      _owed = !done;
      notifyListeners();
      // A check that failed is only made again for another Flipper, mode or
      // firmware. One that does not say what it runs would be asked without end.
      if (_owed || _now != asked) _followMode();
    }
  }

  /// Answers whether the check came to an end, with an answer or a failure.
  Future<bool> _refresh(CatalogMode mode, {required bool force}) async {
    final flipper = client.deviceToken;
    try {
      await catalog.ensureDeviceFilters(required: true);
      final asked = (flipper: flipper, mode: mode, sdk: catalog.targetSdk);
      if (_checkedFor != asked) _forget();
      _checkedFor = asked;
      if (force) {
        await manifests.refresh(force: true);
        if (flipper.isStale) return false;
      }
      await _awaitManifests();
      // Or the request would go out without the firmware in it.
      await catalog.settled();
      if (_now != asked) return false;

      final installed = <String, AppManifest>{};
      for (final m in manifests.all) {
        if (m.uid.isNotEmpty) installed[m.uid] = m;
      }

      final catalogUids = installed.keys
          .where((uid) => !uid.startsWith(kAtpUidPrefix))
          .toList();
      final cards = catalogUids.isEmpty
          ? const <AppCard>[]
          : await api.fetchAppsByUids(catalogUids);
      await catalog.settled();
      if (_now != asked) return false;
      _cardsByUid
        ..clear()
        ..addEntries(
          cards.where((c) => c.id.isNotEmpty).map((c) => MapEntry(c.id, c)),
        )
        ..addEntries(_atpCards(installed.keys));
      _ignoreSdkMismatch = catalog.ignoreSdkMismatch;
      _rebuild(installed);
      _loaded = _canLookUp(installed.keys);
      final withVer = installed.values
          .where((m) => m.versionUid.isNotEmpty)
          .length;
      LogService.info(
        '[Updates] installed=${installed.length} withVersionUid=$withVer '
        'cards=${cards.length} updates=${_updates.length}',
      );
    } catch (e) {
      // _updates keeps whatever the last successful refresh for this mode and
      // firmware left, and is empty without one. [failed] is what separates
      // that from an answer, because the count cannot.
      _failed = true;
      LogService.warn('[Updates] refresh failed: $e');
    }
    return true;
  }

  /// Makes the check again that is [_owed], or that was made for another
  /// Flipper, mode or firmware.
  void _followMode() {
    if (_loading || catalog.mode.value == CatalogMode.resolving) return;
    if (!_owed && (_checkedFor == null || _checkedFor == _now)) return;
    unawaited(guarded('[Updates] check again', refresh));
  }

  void _forget() {
    _cardsByUid.clear();
    _updates = const [];
    _loaded = false;
    _failed = false;
  }

  Future<void> _awaitManifests() async {
    await manifests.ensureFresh();
    await until(manifests, () => !manifests.loading).timeout(
      const Duration(seconds: 30),
      onTimeout: () => LogService.warn(
        '[Updates] the installed apps are still being read after 30 s',
      ),
    );
  }

  /// Whether [uids] are all there is on the Flipper, and none of them waits for
  /// a release index that is not here: [_atpCards] leaves those out in silence.
  bool _canLookUp(Iterable<String> uids) =>
      manifests.loaded &&
      (AtpSource.instance.block != null ||
          !uids.any((uid) => uid.startsWith(kAtpUidPrefix)));

  Iterable<MapEntry<String, AppCard>> _atpCards(Iterable<String> uids) sync* {
    final source = AtpSource.instance;
    final api = source.block?.api ?? '';
    for (final uid in uids) {
      if (!uid.startsWith(kAtpUidPrefix)) continue;
      final entry = source.entryFor(uid.substring(kAtpUidPrefix.length));
      if (entry == null) continue;
      yield MapEntry(uid, AppCard.fromAtp(entry, api: api));
    }
  }

  void _recompute() {
    if (_cardsByUid.isEmpty) return;
    final installed = <String, AppManifest>{};
    for (final m in manifests.all) {
      if (m.uid.isNotEmpty) installed[m.uid] = m;
    }
    _rebuild(installed);
    notifyListeners();
  }

  void _rebuild(Map<String, AppManifest> installed) {
    final out = <AppUpdate>[];
    for (final entry in installed.entries) {
      final card = _cardsByUid[entry.key];
      if (card == null) continue;
      final manifest = entry.value;
      final state = catalogAppState(
        card: card,
        manifest: manifest,
        targetSdk: _checkedFor?.sdk,
        ignoreSdkMismatch: _ignoreSdkMismatch,
      );
      if (state != CatalogAppState.update) continue;
      out.add(
        AppUpdate(
          alias: _aliasFor(card, manifest),
          card: card,
          manifest: manifest,
        ),
      );
    }
    out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    _updates = out;
  }

  String _aliasFor(AppCard card, AppManifest manifest) {
    if (card.alias.isNotEmpty) return card.alias;
    return manifest.path.isEmpty ? '' : aliasFromFapPath(manifest.path);
  }

  void updateAll() {
    for (final u in _updates) {
      engine.installOrUpdate(u.card);
    }
  }

  void _onEngineChanged() {
    notifyListeners();
  }

  void handleDisconnect() {
    // A Flipper that is only being connected is told of like this, and not
    // with [handleDeviceChange].
    if (_checkedFor?.flipper.isStale ?? false) _forget();
    _loaded = false;
    notifyListeners();
  }

  void handleDeviceChange() {
    _forget();
    notifyListeners();
  }

  @override
  void dispose() {
    manifests.removeListener(_recompute);
    engine.removeListener(_onEngineChanged);
    catalog.mode.removeListener(_followMode);
    super.dispose();
  }
}
