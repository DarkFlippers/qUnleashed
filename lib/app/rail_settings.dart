import '../services/logging.dart';
import '../services/prefs_reader.dart';
import '../services/settings/persist.dart';
import '../services/settings/store.dart';

/// Whether the side bar of a wide window shows its destinations' names or
/// only their icons, remembered across launches.
///
/// Expanded until the user collapses it. The rail used to be icons alone with
/// nothing on hover either, so the fourteen destinations could only be told
/// apart by opening each one; a user who knows them can fold the names away
/// with the button at the top of the bar.
///
/// Not a `static final instance`: `main()` builds it and the shell is handed
/// it. ADR 0002.
///
/// **Read before the first frame, not after it.** `_runApp` awaits [load]
/// before `runApp`, so a user who collapsed the bar does not watch it open and
/// fold again at every launch. That is also why this store, unlike
/// `ArchiveSortSettings`, needs no guard against a change that beats the read:
/// there is no button on screen until the read is over.
class RailSettings extends PrefsBackedSettings {
  static const String _prefExpanded = 'nav.rail_expanded';
  static const bool _defaultExpanded = true;

  bool _expanded = _defaultExpanded;

  /// Whether the names are shown. What the bar draws also depends on the
  /// window: one too narrow for the names keeps the icons whatever this says.
  bool get expanded => _expanded;

  @override
  void readFrom(PrefsReader reader) {
    _expanded = reader.or<bool>(_prefExpanded, _defaultExpanded);
    reader.report('[Rail]');
  }

  /// Losing this costs one press of the button, so it is a line and not a
  /// notice.
  ///
  /// `warn` and not `caught`: `lib/app` is not in
  /// `test/caught_budget_test.dart`'s map, so it is allowed none, and `caught`
  /// here is a red suite and a budget raised for a log line. `DeviceSettings`,
  /// `HomeWidgetSettings`, `MapSettings` and `DiagnosticsSettings` write this
  /// line at `warn` too.
  @override
  void onLoadFailed(Object error, StackTrace stack) {
    LogService.warn('[Rail] load failed: ${LogService.describe(error, stack)}');
  }

  @override
  void resetFields() => _expanded = _defaultExpanded;

  Future<void> setExpanded(bool value) async {
    if (_expanded == value) return;
    _expanded = value;
    notifyListeners();
    await persistSetting(
      _prefExpanded,
      (prefs) => prefs.setBool(_prefExpanded, value),
    );
  }
}
