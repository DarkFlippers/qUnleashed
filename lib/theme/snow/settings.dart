import '../../services/logging.dart';
import '../../services/prefs_reader.dart';
import '../../services/settings/persist.dart';
import '../../services/settings/store.dart';

/// Whether snow falls over the app in the holiday season, remembered across
/// launches.
///
/// On until the user turns it off. The season itself is not a setting:
/// `isSnowSeason` decides when, this decides whether.
///
/// Not a `static final instance`: `_runApp` builds it and hands it to the
/// app, which gives it to the overlay directly and to the Theme screen through
/// `SnowScope`. ADR 0002.
///
/// **Read before the first frame**, for `RailSettings`' reason: a user who
/// turned the snow off should not watch it fall for a frame at every launch
/// until the read lands. So, like that store, it needs no guard against a
/// change that beats the read - the switch is not on screen until it is over.
class SnowSettings extends PrefsBackedSettings {
  static const String _prefEnabled = 'theme.snow';
  static const bool _defaultEnabled = true;

  bool _enabled = _defaultEnabled;

  /// Whether the user wants the snow. Whether any falls also depends on the
  /// date and on the system's reduce-motion setting.
  bool get enabled => _enabled;

  @override
  void readFrom(PrefsReader reader) {
    _enabled = reader.or<bool>(_prefEnabled, _defaultEnabled);
    reader.report('[Snow]');
  }

  /// Losing this costs one tap of the switch, so it is a line and not a
  /// notice.
  ///
  /// `warn` and not `caught`: `lib/theme` has no entry in
  /// `test/caught_budget_test.dart`'s map, so it is allowed none.
  @override
  void onLoadFailed(Object error, StackTrace stack) {
    LogService.warn('[Snow] load failed: ${LogService.describe(error, stack)}');
  }

  @override
  void resetFields() => _enabled = _defaultEnabled;

  Future<void> setEnabled(bool value) async {
    if (_enabled == value) return;
    _enabled = value;
    notifyListeners();
    await persistSetting(
      _prefEnabled,
      (prefs) => prefs.setBool(_prefEnabled, value),
    );
  }
}
