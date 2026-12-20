import '../../services/logging.dart';
import '../../services/prefs_reader.dart';
import '../../services/settings/persist.dart';
import '../../services/settings/store.dart';

/// The icon's winter: December through February, by the phone's clock.
///
/// Deliberately wider than snow's window - [isSnowSeason] ends January 14 -
/// because the snow dresses the holidays while the hat dresses the winter.
/// The two are separate functions on purpose: one window moving must not
/// move the other with it. The month test is leap-proof by itself -
/// February ends when it ends, the 28th or the 29th - so "until the end of
/// February" needs no leap-year branch.
bool isIconSeason(DateTime date) =>
    date.month == DateTime.december ||
    date.month == DateTime.january ||
    date.month == DateTime.february;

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

/// Which launcher icon the app wears, and whether the clock decides it.
///
/// Two settings, kept apart the way this page keeps every automatic switch
/// apart from a manual choice: [autoSeason] says whether the season is
/// checked - on, every launch puts the icon to the date, the hat through
/// [isIconSeason]'s winter and the shipped icon outside it; off, the worn
/// icon is a frozen manual choice and only the picker moves it. The stored
/// icon is what the off state wears, and what turning the switch off freezes.
///
/// Not a `static final instance`: `_runApp` builds it and hands it to the
/// app, which gives it to the Theme screen through `IconScope`. ADR 0002.
///
/// **Read before the first frame**, for `SnowSettings`' reason - and the
/// read is also what the launch-time launcher sync runs with, so a desktop
/// or web choice survives a relaunch instead of lasting one session.
class IconSettings extends PrefsBackedSettings {
  static const String _prefIcon = 'theme.icon';
  static const String _prefAutoSeason = 'theme.icon.auto';

  /// The icon the season wears: the festive hat through the winter -
  /// [isIconSeason]'s window - and the shipped Unleashed icon outside it.
  /// The season itself is not a setting, for `SnowSettings`' reason: the
  /// clock decides when, [autoSeason] decides whether it is asked.
  static AppIcon defaultIcon(DateTime now) =>
      isIconSeason(now) ? AppIcon.festive : AppIcon.unleashed;

  AppIcon _icon = defaultIcon(DateTime.now());
  bool _autoSeason = true;

  /// Which icon the launcher wears. Whether it wears it also depends on
  /// [syncLauncherIcon] having run with it - which `_runApp` does at every
  /// launch, and the Theme screen's controls do on every tap.
  AppIcon get icon => _icon;

  /// Whether the clock decides the icon. On - the default - every launch
  /// re-decides it, and [setAutoSeason] re-decides at the tap too, so
  /// winter's hat needs no launch to arrive. Off, the worn icon is frozen
  /// as a manual choice: the same shape the theme's automatic switches
  /// take, off never throwing the current value away.
  bool get autoSeason => _autoSeason;

  @override
  void readFrom(PrefsReader reader) {
    _autoSeason = reader.or<bool>(_prefAutoSeason, true);
    _icon = _autoSeason
        // On means the clock decides from this moment: the stored icon is
        // what the last manual choice left behind, not what is worn.
        ? defaultIcon(DateTime.now())
        : AppIcon.parse(reader.orNull<String>(_prefIcon)) ??
              defaultIcon(DateTime.now());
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
  void resetFields() {
    _icon = defaultIcon(DateTime.now());
    _autoSeason = true;
  }

  /// The Theme screen's switch: whether the clock decides the icon. Turning
  /// it on decides at the tap - the seasonal icon is worn this moment, not
  /// at the next launch - and turning it off freezes the worn icon as a
  /// manual choice, so neither direction throws the current icon away.
  Future<void> setAutoSeason(bool value) async {
    if (_autoSeason == value) return;
    _autoSeason = value;
    if (value) _icon = defaultIcon(DateTime.now());
    notifyListeners();
    await _persist();
  }

  /// A tap in the Theme screen's picker: the user has chosen, so the season
  /// stops deciding and the switch turns itself off. The early return is a
  /// re-statement of the worn icon with the automatic already off - the one
  /// state where the tap changes nothing at all. Tapping the worn icon
  /// while the automatic is on still runs: the choice is what turns it off.
  Future<void> pickIcon(AppIcon value) async {
    if (_icon == value && !_autoSeason) return;
    _autoSeason = false;
    _icon = value;
    notifyListeners();
    await _persist();
  }

  /// Writes both halves of the setting. [persistSetting] performs one write
  /// per call for its own reason - the two are one choice here, and the
  /// next launch reads them together.
  Future<void> _persist() async {
    await persistSetting(
      _prefAutoSeason,
      (prefs) => prefs.setBool(_prefAutoSeason, _autoSeason),
    );
    await persistSetting(
      _prefIcon,
      (prefs) => prefs.setString(_prefIcon, _icon.wire),
    );
  }
}
