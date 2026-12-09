import '../../../../services/logging.dart';
import '../../../../services/prefs_reader.dart';
import '../../../../services/settings/persist.dart';
import '../../../../services/settings/store.dart';

/// The CLI's text size, remembered across launches.
///
/// `null` until the user changes it, and while it is, the page picks by
/// platform - see [CliSettings.defaultFontSize]. Absence is null rather than
/// a stored default (ADR 0009), so a better default later reaches everyone
/// who never chose.
///
/// Not a `static final instance`: the page makes its own, and a test hands
/// one in. ADR 0002.
class CliSettings extends PrefsBackedSettings {
  static const String _prefFontSize = 'cli.font_size';

  static const double minFontSize = 6;
  static const double maxFontSize = 24;

  /// What a size nobody chose is, on a phone and on a desktop.
  ///
  /// 10 on a phone or a tablet, 13 on a desktop. Until #594 the page picked
  /// by width instead - 6 below 800 px, 13 above - so a phone's cell was
  /// 3.6 px wide and a long-press could not land on one. A tablet got 13 in
  /// landscape and usually 6 in portrait, and starts at 10 either way now; a
  /// narrow desktop window got 6.
  static double defaultFontSize({required bool touch}) => touch ? 10 : 13;

  double? _fontSize;

  /// The size the user chose, or null for [defaultFontSize].
  double? get fontSize => _fontSize;

  @override
  void readFrom(PrefsReader reader) {
    // A read landing after [rememberFontSize] does not put the stored size
    // back over the one just picked - see [PrefsBackedSettings.readFrom].
    if (!chosen) {
      final stored = reader.orNull<double>(_prefFontSize);
      _fontSize = stored?.clamp(minFontSize, maxFontSize);
    }
    reader.report('[CLI]');
  }

  /// Losing this costs a text size, so it is a line and not a notice.
  @override
  void onLoadFailed(Object error, StackTrace stack) {
    LogService.warn(
      '[CLI] text size load failed: ${LogService.describe(error, stack)}',
    );
  }

  @override
  void resetFields() => _fontSize = null;

  Future<void> rememberFontSize(double size) async {
    markChosen();
    final clamped = size.clamp(minFontSize, maxFontSize);
    _fontSize = clamped;
    notifyListeners();
    await persistSetting(
      _prefFontSize,
      (prefs) => prefs.setDouble(_prefFontSize, clamped),
    );
  }
}
