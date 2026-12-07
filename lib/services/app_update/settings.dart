import '../logging.dart';
import '../prefs_reader.dart';
import '../settings/persist.dart';
import '../settings/store.dart';
import 'release_feed.dart';

/// The update channel the user picked, if they picked one.
///
/// Null until they do, so the default can follow the running build rather
/// than being written down once and outliving it: a dev build offers dev
/// builds, a release offers releases. A stored value always wins, so someone
/// who installed a dev build to try one fix and switched to Stable stays there.
class AppUpdateSettings extends PrefsBackedSettings {
  static const String _prefChannel = 'app_update.channel';

  AppUpdateChannel? _channel;

  /// The stored choice, or null for none.
  AppUpdateChannel? get channel => _channel;

  @override
  void readFrom(PrefsReader reader) {
    // A name this build does not know - a channel a newer build added, read
    // after a downgrade - is the same as none: the build's own default.
    _channel = AppUpdateChannel.parse(reader.orNull<String>(_prefChannel));
    reader.report('[AppUpdate]');
  }

  @override
  void onLoadFailed(Object error, StackTrace stack) {
    // The channel falls back to the build's own, which for nearly everyone is
    // the one they would have picked; the line is for the user who did not.
    LogService.caught(
      '[AppUpdate] settings load failed: ${LogService.describe(error, stack)}',
    );
  }

  @override
  void resetFields() => _channel = null;

  Future<void> setChannel(AppUpdateChannel value) async {
    if (_channel == value) return;
    _channel = value;
    notifyListeners();
    await persistSetting(
      _prefChannel,
      (prefs) => prefs.setString(_prefChannel, value.name),
    );
  }
}
