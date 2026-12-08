import '../../../services/logging.dart';
import '../../../services/prefs_reader.dart';
import '../../../services/settings/persist.dart';
import '../../../services/settings/store.dart';

/// What a clean-up of a user dictionary takes out, remembered across
/// launches: the choice last confirmed.
///
/// Duplicates by default, and not the keys the system dictionary has too:
/// taking those out moves them behind the whole user dictionary, which is a
/// choice about order rather than tidiness.
///
/// Not a `static final instance`: the overview builds it, or is handed one,
/// and hands it to each dictionary's page. ADR 0002.
class KeyDictCleanUpSettings extends PrefsBackedSettings {
  static const String _prefDuplicates = 'key_dicts.clean_up_duplicates';
  static const String _prefInSystem = 'key_dicts.clean_up_in_system';
  static const bool _defaultDuplicates = true;
  static const bool _defaultInSystem = false;

  bool _duplicates = _defaultDuplicates;
  bool _inSystem = _defaultInSystem;

  /// Set by [remember], so that a read landing after it does not put the
  /// stored choice back over the one just made - see
  /// [PrefsBackedSettings.readFrom].
  bool _chosen = false;

  bool get duplicates => _duplicates;
  bool get inSystem => _inSystem;

  @override
  void readFrom(PrefsReader reader) {
    if (!_chosen) {
      _duplicates = reader.or<bool>(_prefDuplicates, _defaultDuplicates);
      _inSystem = reader.or<bool>(_prefInSystem, _defaultInSystem);
    }
    reader.report('[KeyDict]');
  }

  /// Losing this costs two ticks in a dialog, so it is a line and not a
  /// notice - at `warn`, as the other stores write it.
  @override
  void onLoadFailed(Object error, StackTrace stack) {
    LogService.warn(
      '[KeyDict] clean-up choice load failed: '
      '${LogService.describe(error, stack)}',
    );
  }

  @override
  void resetFields() {
    _duplicates = _defaultDuplicates;
    _inSystem = _defaultInSystem;
    _chosen = false;
  }

  /// Keeps [duplicates] and [inSystem] as the next clean-up's choice. Two
  /// preferences, each written on its own: neither depends on the other, so
  /// one that does not stick costs only itself.
  Future<void> remember({
    required bool duplicates,
    required bool inSystem,
  }) async {
    _chosen = true;
    _duplicates = duplicates;
    _inSystem = inSystem;
    notifyListeners();
    await persistSetting(
      _prefDuplicates,
      (prefs) => prefs.setBool(_prefDuplicates, duplicates),
    );
    await persistSetting(
      _prefInSystem,
      (prefs) => prefs.setBool(_prefInSystem, inSystem),
    );
  }
}
