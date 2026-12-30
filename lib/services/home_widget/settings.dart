import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../settings/persist.dart';
import '../settings/store.dart';

import '../logging.dart';
import '../prefs_reader.dart';
import 'service.dart';

/// Where the widget takes its colors from. All three follow the phone's
/// light/dark mode for the surface.
enum WidgetTheme {
  /// The app's own theme surfaces, the category color as accent.
  categories,

  /// The firmware looks: dark Unleashed when the phone is dark, light OFW
  /// when it is light.
  system,

  /// The phone's Material You colors throughout.
  material,
}

enum WidgetIconStyle { solid, tinted, plain }

enum WidgetBorder { none, thin, accent }

enum WidgetCaptionSize { small, normal, large }

/// Everything the user can set about how the widgets look, as one value.
///
/// A record, so a setting added here does not compile until it is also in the
/// defaults, the read, [_LookSettingsFields.copyWith] and
/// [_LookSettingsFields.toMap]. `nothing stored pushes what the native store
/// ships with` then fails until `WidgetSettings.kt` has the same name and
/// default. The getter, the setter and what the widget does with it are not
/// checked.
///
/// A record also compares by its fields. A class would need the list once more
/// for `==`, and a field forgotten there would make its setter do nothing.
typedef _LookSettings = ({
  WidgetTheme theme,
  WidgetIconStyle iconStyle,
  WidgetBorder border,
  bool captionShown,
  WidgetCaptionSize captionSize,
});

extension _LookSettingsFields on _LookSettings {
  _LookSettings copyWith({
    WidgetTheme? theme,
    WidgetIconStyle? iconStyle,
    WidgetBorder? border,
    bool? captionShown,
    WidgetCaptionSize? captionSize,
  }) => (
    theme: theme ?? this.theme,
    iconStyle: iconStyle ?? this.iconStyle,
    border: border ?? this.border,
    captionShown: captionShown ?? this.captionShown,
    captionSize: captionSize ?? this.captionSize,
  );

  /// The look under the names `WidgetSettings.kt` reads. A name misspelled here
  /// is read there as absent, so the launcher keeps the old value and nothing
  /// says so. `a setter after a good read pushes the whole look` checks all
  /// five.
  ///
  /// A new field does not compile until the pattern names it, and the analyzer
  /// then warns until the map uses it. Hence the `switch`: in
  /// `final (:theme, ...) = this` a name left unused is not reported.
  Map<String, Object> toMap() => switch (this) {
    (
      :final theme,
      :final iconStyle,
      :final border,
      :final captionShown,
      :final captionSize,
    ) =>
      {
        'theme': theme.name,
        'iconStyle': iconStyle.name,
        'border': border.name,
        'captionShown': captionShown,
        'captionSize': captionSize.name,
      },
  };
}

/// How the home-screen widgets look. Persisted here and mirrored to the
/// native store on every change, which redraws every widget at once.
class HomeWidgetSettings extends PrefsBackedSettings {
  HomeWidgetSettings._();

  static final HomeWidgetSettings instance = HomeWidgetSettings._();

  static const String _prefix = 'home_widget.';

  /// The same values as `WidgetSettings.DEFAULT` on the native side, so a
  /// widget drawn from either looks like a fresh install. Change both together.
  static const _LookSettings _defaults = (
    theme: WidgetTheme.categories,
    iconStyle: WidgetIconStyle.solid,
    border: WidgetBorder.none,
    captionShown: true,
    captionSize: WidgetCaptionSize.normal,
  );

  /// What the user chose, and what the settings page shows. A refused write does
  /// not take it back: the control stays where the user put it. #120.
  _LookSettings _onScreen = _defaults;

  /// What the next launch will read back, and so what the launcher is told.
  ///
  /// The native store is a second durable copy, and every widget is drawn from
  /// it while the app is not running. A refused value sent there would stay on
  /// the home screen until [sync] took it away at the next launch. #120.
  ///
  /// A key that was absent or unreadable is in here as its default, which is
  /// what the next launch makes of it too.
  ///
  /// **Until a read lands these are only the defaults**, and must not be sent:
  /// [sync] and [_set] both check [loaded] first.
  _LookSettings _stored = _defaults;

  WidgetTheme get theme => _onScreen.theme;
  WidgetIconStyle get iconStyle => _onScreen.iconStyle;
  WidgetBorder get border => _onScreen.border;
  bool get captionShown => _onScreen.captionShown;
  WidgetCaptionSize get captionSize => _onScreen.captionSize;

  @override
  void readFrom(PrefsReader reader) {
    T pick<T extends Enum>(List<T> values, String key, T fallback) {
      final raw = reader.orNull<String>('$_prefix$key');
      for (final v in values) {
        if (v.name == raw) return v;
      }
      return fallback;
    }

    _onScreen = _stored = (
      theme: pick(WidgetTheme.values, 'theme', _defaults.theme),
      iconStyle: pick(
        WidgetIconStyle.values,
        'icon_style',
        _defaults.iconStyle,
      ),
      border: pick(WidgetBorder.values, 'border', _defaults.border),
      captionShown: reader.or('${_prefix}caption', _defaults.captionShown),
      captionSize: pick(
        WidgetCaptionSize.values,
        'caption_size',
        _defaults.captionSize,
      ),
    );

    reader.report('[HomeWidgetSettings]');
  }

  @override
  void onLoadFailed(Object error, StackTrace stack) {
    LogService.warn(
      '[HomeWidgetSettings] load failed: ${LogService.describe(error, stack)}',
    );
  }

  @override
  void resetFields() {
    _onScreen = _stored = _defaults;

    push = HomeWidgetService.instance.pushSettings;
  }

  /// Where [sync] and [_set] send the look.
  ///
  /// A seam rather than a direct call because the alternative - overriding
  /// `HomeWidgetService.supported` - arms six platform entry points to make
  /// one line of behaviour observable, and off Android the rest of them
  /// invoke a channel with no native half. This narrows it to the one call
  /// that matters and lets a test record what was sent.
  @visibleForTesting
  Future<void> Function(Map<String, Object> settings) push =
      HomeWidgetService.instance.pushSettings;

  /// Sends the stored look to the native store, e.g. at app start.
  ///
  /// Skipped when the read did not land. The native store is a separate,
  /// durable copy that every widget is drawn from, so pushing the defaults
  /// after a failed read would replace the user's look with one they never
  /// chose - and keep doing it at every launch, since the bad state persists.
  /// Leaving the last good look in place loses nothing.
  Future<void> sync() async {
    await load();
    if (!loaded) return;
    await push(_stored.toMap());
  }

  Future<void> setTheme(WidgetTheme v) =>
      _setEnum('theme', v, (look) => look.copyWith(theme: v));
  Future<void> setIconStyle(WidgetIconStyle v) =>
      _setEnum('icon_style', v, (look) => look.copyWith(iconStyle: v));
  Future<void> setBorder(WidgetBorder v) =>
      _setEnum('border', v, (look) => look.copyWith(border: v));
  Future<void> setCaptionSize(WidgetCaptionSize v) =>
      _setEnum('caption_size', v, (look) => look.copyWith(captionSize: v));
  Future<void> setCaptionShown(bool v) => _set(
    'caption',
    (look) => look.copyWith(captionShown: v),
    (prefs, at) => prefs.setBool(at, v),
  );

  /// Four of the five are an enum stored as its [Enum.name], which is how
  /// [readFrom] reads them back.
  Future<void> _setEnum(
    String key,
    Enum v,
    _LookSettings Function(_LookSettings look) apply,
  ) => _set(key, apply, (prefs, at) => prefs.setString(at, v.name));

  /// [apply] makes the one change, to either look: [_onScreen] moves at once
  /// and [_stored] only when the store has taken it.
  ///
  /// [write] is handed the key with [_prefix] already on it, so no setter has
  /// to add it.
  Future<void> _set(
    String key,
    _LookSettings Function(_LookSettings look) apply,
    Future<bool> Function(SharedPreferences prefs, String at) write,
  ) async {
    // Measured against both looks, because a refused write leaves the user's
    // choice on screen and the old one stored. Against the screen alone,
    // re-picking the same value would be a no-op, so a setting refused once
    // could not be retried for the rest of the session - the user's only route
    // back would be picking another and picking this again.
    final picked = apply(_onScreen);
    if (picked == _onScreen && apply(_stored) == _stored) return;
    if (!loaded) {
      // The same reason [sync] gates its push: until a read lands the other
      // four are the defaults, so honouring one tap here would replace the
      // user's look with one they never chose. The page reads its state from
      // this store, so the control does not move and only the log says why.
      // Since #124 a store that will not open no longer stops the app from
      // starting, so this can happen.
      LogService.warn('[HomeWidgetSettings] "$key" not applied: never read');
      return;
    }
    _onScreen = picked;
    notifyListeners();
    // Persisted first, and nothing below happens unless the store took it:
    // [_stored] says why the launcher is never sent a refused value. The change
    // is made to [_stored] as it is now, not to a copy from before the wait,
    // because another setting may have been stored meanwhile.
    final at = '$_prefix$key';
    if (!await persistSetting(at, (prefs) => write(prefs, at))) return;
    _stored = apply(_stored);
    await push(_stored.toMap());
  }
}
