import '../../services/logging.dart';
import '../../services/prefs_reader.dart';
import '../../services/settings/persist.dart';
import '../../services/settings/store.dart';
import '../snow/snowfall.dart';

/// Which launcher icon the app wears.
///
/// [unleashed] is the icon that ships; [IconSettings.defaultIcon] decides
/// which of the variants is worn until the user picks one. The enum is the
/// shape more variants will extend - a new value is a new branch in
/// [syncLauncherIcon]'s mapping and nothing stored becomes stale, because
/// [wire] is what the preference holds and an unknown one falls back to the
/// default.
enum AppIcon {
  unleashed('unleashed'),
  festive('festive');

  const AppIcon(this.wire);

  /// The string stored under the preference key.
  final String wire;

  /// The variant [wire] names, or null when nothing stored matches - a value
  /// this build has not met yet, or one a future build removed. Both fall
  /// back to the default rather than fail.
  static AppIcon? parse(String? wire) {
    for (final icon in AppIcon.values) {
      if (icon.wire == wire) return icon;
    }
    return null;
  }
}

/// Which launcher icon the user wants, remembered across launches.
///
/// Not a `static final instance`: `_runApp` builds it and hands it to the
/// app, which gives it to the Theme screen through `IconScope`. ADR 0002.
///
/// **Read before the first frame**, for `SnowSettings`' reason - and the
/// read is also what the launch-time launcher sync runs with, so a desktop
/// or web choice survives a relaunch instead of lasting one session.
class IconSettings extends PrefsBackedSettings {
  static const String _prefIcon = 'theme.icon';

  /// The icon a fresh install wears: the festive hat through the holiday
  /// season - the same window [isSnowSeason] covers - and the shipped
  /// Unleashed icon outside it. The season is not a setting, for
  /// `SnowSettings`' reason: an install made in February starts shipped and
  /// one made in December starts festive, and either becomes whatever the
  /// user picks the moment they pick it.
  static AppIcon defaultIcon(DateTime now) =>
      isSnowSeason(now) ? AppIcon.festive : AppIcon.unleashed;

  AppIcon _icon = defaultIcon(DateTime.now());

  /// Which icon the user wants. Whether the launcher wears it also depends on
  /// [syncLauncherIcon] having run with it - which `_runApp` does at every
  /// launch, and the Theme screen's switch does on every tap.
  AppIcon get icon => _icon;

  @override
  void readFrom(PrefsReader reader) {
    final wire = reader.orNull<String>(_prefIcon);
    _icon = AppIcon.parse(wire) ?? defaultIcon(DateTime.now());
    reader.report('[Icon]');
  }

  /// Losing this costs one tap of the switch, so it is a line and not a
  /// notice.
  ///
  /// `warn` and not `caught`: `lib/theme` has no entry in
  /// `test/caught_budget_test.dart`'s map, so it is allowed none.
  @override
  void onLoadFailed(Object error, StackTrace stack) {
    LogService.warn('[Icon] load failed: ${LogService.describe(error, stack)}');
  }

  @override
  void resetFields() => _icon = defaultIcon(DateTime.now());

  Future<void> setIcon(AppIcon value) async {
    if (_icon == value) return;
    _icon = value;
    notifyListeners();
    await persistSetting(
      _prefIcon,
      (prefs) => prefs.setString(_prefIcon, value.wire),
    );
  }
}
