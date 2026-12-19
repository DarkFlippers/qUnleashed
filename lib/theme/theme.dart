import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/settings/persist.dart';

import '../components/config.dart';
import '../services/logging.dart';
import '../services/prefs_reader.dart';

/// The light/dark axis, and which source answers it.
///
/// One of the two independent axes of the theme. The other is the accent
/// ([ThemeAccentChoice]); the settings screen draws each as its own controls,
/// and [QAppThemeController.applyPreset] is the only place the two are set
/// together - which is what a preset is.
enum QBrightness { system, dark, light }

/// The accent axis: the firmware's own colour, or one picked by hand.
///
/// Two shapes with different equality, because `==` between them is what
/// `setAccent`'s early return reads: re-picking the colour the firmware
/// already answers with is a no-op, and so is re-picking the same manual
/// colour. Value equality on [QThemeAccent.manual] makes the second hold;
/// the two shapes never equal each other, which is what keeps the
/// by-firmware half distinct from any manual colour.
sealed class ThemeAccentChoice {
  const ThemeAccentChoice();

  /// The firmware's colour answers for the accent.
  const factory ThemeAccentChoice.byFirmware() = ThemeAccentByFirmware;

  /// A hand-picked colour.
  const factory ThemeAccentChoice.manual(Color color) = ThemeAccentManual;

  /// The picked colour, or null while the firmware answers for it.
  Color? get color => switch (this) {
    ThemeAccentByFirmware() => null,
    ThemeAccentManual(:final color) => color,
  };
}

final class ThemeAccentByFirmware extends ThemeAccentChoice {
  const ThemeAccentByFirmware() : super();
}

final class ThemeAccentManual extends ThemeAccentChoice {
  const ThemeAccentManual(this.color) : super();

  @override
  final Color color;

  @override
  bool operator ==(Object other) =>
      other is ThemeAccentManual && other.color == color;

  @override
  int get hashCode => color.hashCode;
}

class QAppThemeController extends ChangeNotifier with WidgetsBindingObserver {
  QAppThemeController._() {
    WidgetsBinding.instance.addObserver(this);
  }

  static const String _prefThemeMode = 'theme.mode';
  static const String _prefBrightness = 'theme.brightness';
  static const String _prefAccent = 'theme.accent';

  static final QAppThemeController instance = QAppThemeController._();

  final FirmwareConfig _config = QAppConfig.firmware;
  FirmwareEntry _activeFirmware = QAppConfig.defaultFirmware;
  QBrightness _brightness = QBrightness.system;
  ThemeAccentChoice _accentChoice = const ThemeAccentChoice.byFirmware();

  FirmwareConfig get config => _config;
  FirmwareEntry get activeFirmware => _activeFirmware;

  /// The light/dark axis as the user left it: the stored choice, or the
  /// automatic one.
  QBrightness get brightnessChoice => _brightness;

  /// The accent axis as the user left it: the firmware's colour, or a
  /// picked one.
  ThemeAccentChoice get accentChoice => _accentChoice;

  /// Whether a preset on the settings screen matches the current pair of
  /// axes. A combination no preset draws clears the preset balls, so the
  /// selection never lies.
  bool matchesPreset({
    required QBrightness brightness,
    required Color accent,
  }) => _brightness == brightness && _accentChoice.color == accent;

  Brightness get brightness {
    switch (_brightness) {
      case QBrightness.system:
        return WidgetsBinding.instance.platformDispatcher.platformBrightness;
      case QBrightness.dark:
        return Brightness.dark;
      case QBrightness.light:
        return Brightness.light;
    }
  }

  /// The accent colour. [ThemeAccentChoice.byFirmware] keeps the old rule -
  /// the first configured firmware whose darkness matches the current
  /// brightness - so every build upgraded from before the axis existed draws
  /// the same theme it drew before.
  Color get accent {
    final chosen = _accentChoice.color;
    if (chosen != null) return chosen;
    final wantDark = isDark;
    for (final firmware in _config.firmwares) {
      if (_firmwareIsDark(firmware) == wantDark) {
        return firmware.colors.primary;
      }
    }
    return _activeFirmware.colors.primary;
  }

  bool get isDark => brightness == Brightness.dark;

  static bool _firmwareIsDark(FirmwareEntry firmware) =>
      firmware.shortName.toLowerCase() == 'unlshd';

  /// Reads both axes, and migrates the old one-enum `theme.mode` when the
  /// new keys are absent.
  ///
  /// The migration maps the four old modes onto the new pair: `firmware` and
  /// `system` become the automatic accent with a `system` brightness (the
  /// brightness half of the old firmware mode is what the accent's own
  /// fallback rule already does), `dark` and `light` set their brightness
  /// and leave the accent to the firmware. A wrong-typed or unparseable
  /// value keeps the default, exactly as today.
  Future<void> loadThemeMode() async {
    final PrefsReader reader;
    try {
      reader = PrefsReader(await SharedPreferences.getInstance());
    } catch (e, st) {
      // `_initCore` awaits this, and both entry points await that: `main`
      // ahead of `runApp`, `widgetMain` with no UI at all. So a rejection
      // here is not a theme that falls back - it is an app that never
      // appears, or a widget engine whose link keeper never comes up.
      //
      // installUncaughtHandlers would still record the error - and now that
      // ADR 0013 §1 has made Sentry the only channel, it would even be
      // reported. What it would not carry is which load failed: an uncaught
      // rejection arrives as `[uncaught]` with nothing naming the operation,
      // which is the same argument `guarded` makes. Caught here, it carries
      // its area. #124.
      LogService.warn('[AppTheme] load failed: ${LogService.describe(e, st)}');
      return;
    }
    var changed = false;
    final brightnessKey = reader.orNull<String>(_prefBrightness);
    if (brightnessKey != null) {
      for (final value in QBrightness.values) {
        if (value.name == brightnessKey) {
          if (value != _brightness) {
            _brightness = value;
            changed = true;
          }
          break;
        }
      }
    } else {
      // The migration: an old `theme.mode` value, with no new keys written
      // yet. A store that was opened but holds nothing is a first run, and
      // a first run keeps the defaults without a log line.
      final legacy = reader.orNull<String>(_prefThemeMode);
      if (legacy != null) changed = _migrateLegacyMode(legacy) || changed;
    }
    final accentKey = reader.orNull<String>(_prefAccent);
    if (accentKey != null) {
      final parsed = _parseAccent(accentKey);
      if (parsed != null) {
        if (parsed != _accentChoice) {
          _accentChoice = parsed;
          changed = true;
        }
      }
    }
    reader.report('[AppTheme]');
    if (changed) notifyListeners();
  }

  /// Applies one of the old `theme.mode` values. Returns whether the state
  /// moved, so the caller can batch the notifies.
  bool _migrateLegacyMode(String mode) {
    var changed = false;
    switch (mode) {
      case 'firmware':
      case 'system':
        // Both axes automatic - the defaults, so nothing moves. The old
        // firmware mode's brightness-following is the accent fallback's
        // own rule and keeps working for every upgraded build.
        break;
      case 'dark':
        _brightness = QBrightness.dark;
        changed = true;
      case 'light':
        _brightness = QBrightness.light;
        changed = true;
    }
    return changed;
  }

  /// `'firmware'`, or an `0xAARRGGBB` hex colour. Null when neither.
  static ThemeAccentChoice? _parseAccent(String raw) {
    if (raw == 'firmware') return const ThemeAccentChoice.byFirmware();
    if (!raw.startsWith('0x') || raw.length != 10) return null;
    final value = int.tryParse(raw.substring(2), radix: 16);
    if (value == null) return null;
    return ThemeAccentChoice.manual(Color(value));
  }

  Future<void> setBrightness(QBrightness value) async {
    if (value == _brightness) return;
    _brightness = value;
    notifyListeners();
    await persistSetting(
      _prefBrightness,
      (prefs) => prefs.setString(_prefBrightness, value.name),
    );
  }

  /// Sets the accent to [color]. `null` hands the accent back to the
  /// firmware - [ThemeAccentChoice.byFirmware].
  Future<void> setAccent(Color? color) async {
    // Normalised to a plain `Color`: `Color`'s `==` compares runtime types,
    // and the settings page hands over `MaterialColor`s from `Colors.primaries`.
    // Stored as-is, the same tap would be a no-op before a restart and a
    // change after one, because the reload decodes a plain `Color` back.
    final next = color == null
        ? const ThemeAccentChoice.byFirmware()
        : ThemeAccentChoice.manual(Color(color.toARGB32()));
    if (next == _accentChoice) return;
    _accentChoice = next;
    notifyListeners();
    final raw = color == null ? 'firmware' : _encodeAccent(color);
    await persistSetting(
      _prefAccent,
      (prefs) => prefs.setString(_prefAccent, raw),
    );
  }

  /// Applies a preset: both axes at once, which is the one place on the
  /// settings screen that moves both.
  Future<void> applyPreset({
    required QBrightness brightness,
    required Color accent,
  }) async {
    await setBrightness(brightness);
    await setAccent(accent);
  }

  static String _encodeAccent(Color color) =>
      '0x${color.toARGB32().toRadixString(16).padLeft(8, '0')}'.toUpperCase();

  @override
  void didChangePlatformBrightness() {
    if (_brightness == QBrightness.system) notifyListeners();
  }

  /// Moves the app onto [firmware].
  ///
  /// The entry must be one of the configured ones: the firmware carousel
  /// finds its page by looking the `shortName` up in that config, and an
  /// entry that is not there has no page. `FirmwareCard` notices and writes a
  /// configured entry back over it, so the damage is bounded - but only
  /// because it checks, which is not something to rely on.
  ///
  /// Asserted rather than rejected, because both writers today pick out of
  /// [config] and there is nothing better to do where asserts are off.
  void setActiveFirmware(FirmwareEntry? firmware) {
    if (firmware == null) return;
    assert(
      _config.firmwares.any((e) => e.shortName == firmware.shortName),
      'active firmware "${firmware.shortName}" is not in the config',
    );
    if (identical(_activeFirmware, firmware)) return;
    if (_activeFirmware.shortName == firmware.shortName) return;
    _activeFirmware = firmware;
    notifyListeners();
  }

  void setActiveFirmwareByShortName(String? shortName) {
    final normalized = shortName?.trim().toLowerCase();
    if (normalized == null || normalized.isEmpty) return;
    FirmwareEntry? match;
    final firmwares = _config.firmwares;
    for (final firmware in firmwares) {
      if (firmware.shortName.toLowerCase() == normalized) {
        match = firmware;
        break;
      }
    }
    setActiveFirmware(match);
  }

  void syncFirmwareFromDeviceInfo(Map<String, String> info) {
    final match = _matchFirmware(info);
    if (match != null) {
      setActiveFirmware(match);
    }
  }

  FirmwareEntry? _matchFirmware(Map<String, String> info) {
    final firmwares = _config.firmwares;
    if (firmwares.isEmpty) return null;

    final haystack = info.entries
        .map((entry) => '${entry.key} ${entry.value}'.toLowerCase())
        .join(' ');

    if (haystack.isEmpty) return null;

    FirmwareEntry? best;
    var bestScore = 0;

    for (final firmware in firmwares) {
      final score = _scoreFirmwareMatch(firmware, haystack);
      if (score > bestScore) {
        bestScore = score;
        best = firmware;
      }
    }

    return bestScore > 0 ? best : null;
  }

  int _scoreFirmwareMatch(FirmwareEntry firmware, String haystack) {
    final keywords = <String>{
      firmware.shortName.toLowerCase(),
      firmware.name.toLowerCase(),
      ...firmware.matchKeywords.map((keyword) => keyword.toLowerCase()),
    };

    var score = 0;
    for (final keyword in keywords) {
      if (keyword.isEmpty) continue;
      if (haystack.contains(keyword)) {
        score += keyword.length >= 8 ? 3 : 2;
      }
    }

    return score;
  }
}

@immutable
class QAppColors extends ThemeExtension<QAppColors> {
  const QAppColors({
    required this.background,
    required this.card,
    required this.accent,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.divider,
    required this.info,
    required this.success,
    required this.danger,
    required this.screenBackground,
    required this.screenBorder,
    required this.screenOptionBackground,
    required this.dialogBarrier,
    required this.dialogBackground,
    required this.dialogDivider,
    required this.dialogText,
    required this.dialogMuted,
    required this.terminalBackground,
    required this.terminalHeader,
    required this.terminalText,
    required this.onAccent,
    required this.transparent,
    required this.isDark,
  });

  final Color background;
  final Color card;
  final Color accent;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color divider;
  final Color info;
  final Color success;
  final Color danger;
  final Color screenBackground;
  final Color screenBorder;
  final Color screenOptionBackground;
  final Color dialogBarrier;
  final Color dialogBackground;
  final Color dialogDivider;
  final Color dialogText;
  final Color dialogMuted;
  final Color terminalBackground;
  final Color terminalHeader;
  final Color terminalText;
  final Color onAccent;
  final Color transparent;
  final bool isDark;

  factory QAppColors.build(Brightness brightness, Color accent) {
    final isDark = brightness == Brightness.dark;
    final onAccent = onColorFor(accent);

    if (isDark) {
      return QAppColors(
        background: const Color(0xFF090909),
        card: const Color(0xFF151515),
        accent: accent,
        textPrimary: const Color(0xFFFFFFFF),
        textSecondary: const Color(0xFFC8C8C8),
        textMuted: const Color(0xFF6F6F6F),
        divider: const Color(0xFF2C2C2C),
        info: const Color(0xFF589DFF),
        success: const Color(0xFF2ED34A),
        danger: const Color(0xFFE85858),
        screenBackground: const Color(0xFFDFDFDF),
        screenBorder: const Color(0xFF000000),
        screenOptionBackground: Color.alphaBlend(
          accent.withValues(alpha: 0.12),
          const Color(0xFF151515),
        ),
        dialogBarrier: const Color(0x8A000000),
        dialogBackground: const Color(0xFF1A1A1A),
        dialogDivider: const Color(0xFF2C2C2C),
        dialogText: const Color(0xFFFFFFFF),
        dialogMuted: const Color(0xFF8D8D8D),
        terminalBackground: const Color(0xFF090909),
        terminalHeader: const Color(0xFF151515),
        terminalText: const Color(0xFF90EE90),
        onAccent: onAccent,
        transparent: Colors.transparent,
        isDark: true,
      );
    }

    return QAppColors(
      background: const Color(0xFFF1F1F1),
      card: const Color(0xFFFFFFFF),
      accent: accent,
      textPrimary: const Color(0xFF000000),
      textSecondary: const Color(0xFF616161),
      textMuted: const Color(0xFFAAAAAA),
      divider: const Color(0xFFDFDFDF),
      info: const Color(0xFF589DFF),
      success: const Color(0xFF2ED34A),
      danger: const Color(0xFFE85858),
      screenBackground: const Color(0xFFDFDFDF),
      screenBorder: const Color(0xFF000000),
      screenOptionBackground: Color.alphaBlend(
        accent.withValues(alpha: 0.14),
        const Color(0xFFFFFFFF),
      ),
      dialogBarrier: const Color(0x8A000000),
      dialogBackground: const Color(0xFFFFFFFF),
      dialogDivider: const Color(0xFFDFDFDF),
      dialogText: const Color(0xFF000000),
      dialogMuted: const Color(0xFF7A7A7A),
      terminalBackground: const Color(0xFFF4F4F4),
      terminalHeader: const Color(0xFFFFFFFF),
      terminalText: const Color(0xFF267A26),
      onAccent: onAccent,
      transparent: Colors.transparent,
      isDark: false,
    );
  }

  static Color onColorFor(Color color) => color.computeLuminance() > 0.55
      ? const Color(0xFF0A0A0A)
      : const Color(0xFFFFFFFF);

  @override
  QAppColors copyWith({
    Color? background,
    Color? card,
    Color? accent,
    Color? textPrimary,
    Color? textSecondary,
    Color? textMuted,
    Color? divider,
    Color? info,
    Color? success,
    Color? danger,
    Color? screenBackground,
    Color? screenBorder,
    Color? screenOptionBackground,
    Color? dialogBarrier,
    Color? dialogBackground,
    Color? dialogDivider,
    Color? dialogText,
    Color? dialogMuted,
    Color? terminalBackground,
    Color? terminalHeader,
    Color? terminalText,
    Color? onAccent,
    Color? transparent,
    bool? isDark,
  }) {
    return QAppColors(
      background: background ?? this.background,
      card: card ?? this.card,
      accent: accent ?? this.accent,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textMuted: textMuted ?? this.textMuted,
      divider: divider ?? this.divider,
      info: info ?? this.info,
      success: success ?? this.success,
      danger: danger ?? this.danger,
      screenBackground: screenBackground ?? this.screenBackground,
      screenBorder: screenBorder ?? this.screenBorder,
      screenOptionBackground:
          screenOptionBackground ?? this.screenOptionBackground,
      dialogBarrier: dialogBarrier ?? this.dialogBarrier,
      dialogBackground: dialogBackground ?? this.dialogBackground,
      dialogDivider: dialogDivider ?? this.dialogDivider,
      dialogText: dialogText ?? this.dialogText,
      dialogMuted: dialogMuted ?? this.dialogMuted,
      terminalBackground: terminalBackground ?? this.terminalBackground,
      terminalHeader: terminalHeader ?? this.terminalHeader,
      terminalText: terminalText ?? this.terminalText,
      onAccent: onAccent ?? this.onAccent,
      transparent: transparent ?? this.transparent,
      isDark: isDark ?? this.isDark,
    );
  }

  @override
  QAppColors lerp(ThemeExtension<QAppColors>? other, double t) {
    if (other is! QAppColors) return this;
    return QAppColors(
      background: Color.lerp(background, other.background, t) ?? background,
      card: Color.lerp(card, other.card, t) ?? card,
      accent: Color.lerp(accent, other.accent, t) ?? accent,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t) ?? textPrimary,
      textSecondary:
          Color.lerp(textSecondary, other.textSecondary, t) ?? textSecondary,
      textMuted: Color.lerp(textMuted, other.textMuted, t) ?? textMuted,
      divider: Color.lerp(divider, other.divider, t) ?? divider,
      info: Color.lerp(info, other.info, t) ?? info,
      success: Color.lerp(success, other.success, t) ?? success,
      danger: Color.lerp(danger, other.danger, t) ?? danger,
      screenBackground:
          Color.lerp(screenBackground, other.screenBackground, t) ??
          screenBackground,
      screenBorder:
          Color.lerp(screenBorder, other.screenBorder, t) ?? screenBorder,
      screenOptionBackground:
          Color.lerp(screenOptionBackground, other.screenOptionBackground, t) ??
          screenOptionBackground,
      dialogBarrier:
          Color.lerp(dialogBarrier, other.dialogBarrier, t) ?? dialogBarrier,
      dialogBackground:
          Color.lerp(dialogBackground, other.dialogBackground, t) ??
          dialogBackground,
      dialogDivider:
          Color.lerp(dialogDivider, other.dialogDivider, t) ?? dialogDivider,
      dialogText: Color.lerp(dialogText, other.dialogText, t) ?? dialogText,
      dialogMuted: Color.lerp(dialogMuted, other.dialogMuted, t) ?? dialogMuted,
      terminalBackground:
          Color.lerp(terminalBackground, other.terminalBackground, t) ??
          terminalBackground,
      terminalHeader:
          Color.lerp(terminalHeader, other.terminalHeader, t) ?? terminalHeader,
      terminalText:
          Color.lerp(terminalText, other.terminalText, t) ?? terminalText,
      onAccent: Color.lerp(onAccent, other.onAccent, t) ?? onAccent,
      transparent: Color.lerp(transparent, other.transparent, t) ?? transparent,
      isDark: t < 0.5 ? isDark : other.isDark,
    );
  }

  Color adaptCategoryHeader(Color base) {
    if (isDark) return Color.lerp(base, const Color(0xFF000000), 0.45)!;
    final hue = HSLColor.fromColor(base).hue;
    final maxLuminance = (hue >= 40 && hue <= 70) ? 0.28 : 0.22;
    if (base.computeLuminance() <= maxLuminance) return base;
    return _deepenForWhite(base, maxLuminance);
  }

  static Color _deepenForWhite(Color base, double maxLuminance) {
    final source = HSLColor.fromColor(base);
    var hsl = source.withSaturation((source.saturation + 0.06).clamp(0.0, 1.0));
    while (hsl.toColor().computeLuminance() > maxLuminance &&
        hsl.lightness > 0.01) {
      hsl = hsl.withLightness(hsl.lightness - 0.01);
    }
    return hsl.toColor();
  }
}

ThemeData buildAppTheme(Brightness brightness, Color accent) {
  final colors = QAppColors.build(brightness, accent);
  final colorScheme =
      (colors.isDark ? const ColorScheme.dark() : const ColorScheme.light())
          .copyWith(
            primary: colors.accent,
            onPrimary: colors.onAccent,
            secondary: colors.info,
            onSecondary: colors.onAccent,
            error: colors.danger,
            onError: colors.onAccent,
            surface: colors.card,
            onSurface: colors.textPrimary,
          );
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    scaffoldBackgroundColor: colors.background,
    colorScheme: colorScheme,
    dividerColor: colors.divider,
    dialogTheme: DialogThemeData(backgroundColor: colors.dialogBackground),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(foregroundColor: colors.accent),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        iconSize: 20,
        minimumSize: const Size.square(40),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: colors.accent),
    // Left to the scheme, a selected segment takes the stock M3 teal.
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: SegmentedButton.styleFrom(
        selectedBackgroundColor: colors.accent,
        selectedForegroundColor: colors.onAccent,
        foregroundColor: colors.textPrimary,
      ),
    ),
    // Material 3's bar reads the scheme's inverse colours. This scheme sets
    // none, and copyWith takes them from the base light()/dark() rather than
    // the overrides above: a black bar in light mode and a white one in dark,
    // with an action in plain white or black rather than the accent.
    snackBarTheme: SnackBarThemeData(
      backgroundColor: colors.card,
      contentTextStyle: TextStyle(color: colors.textPrimary, fontSize: 14),
      actionTextColor: colors.accent,
    ),
    extensions: [colors],
  );
}

class FlipperOriginalColors {
  static QAppColors get _colors => QAppColors.build(
    QAppThemeController.instance.brightness,
    QAppThemeController.instance.accent,
  );

  static Color get background => _colors.background;
  static Color get card => _colors.card;
  static Color get accent => _colors.accent;
  static Color get text100 => _colors.textPrimary;
  static Color get text60 => _colors.textSecondary;
  static Color get text30 => _colors.textMuted;
  static Color get text16 => _colors.textMuted;
  static Color get divider => _colors.divider;
  static Color get blue => _colors.info;
  static Color get green => _colors.success;
  static Color get danger => _colors.danger;
  static Color get flipperScreenBackground => _colors.screenBackground;
  static Color get flipperScreenBorder => _colors.screenBorder;
  static Color get flipperScreenOptionsBackground =>
      _colors.screenOptionBackground;
  static Color get dialogBackground => _colors.dialogBackground;
  static Color get dialogDivider => _colors.dialogDivider;
  static Color get dialogText => _colors.dialogText;
  static Color get dialogMuted => _colors.dialogMuted;
  static Color get terminalBackground => _colors.terminalBackground;
  static Color get terminalHeader => _colors.terminalHeader;
  static Color get terminalText => _colors.terminalText;
  static Color get barrier => _colors.dialogBarrier;
  static Color get onAccent => _colors.onAccent;
  static Color get transparent => _colors.transparent;
}

extension QThemeContext on BuildContext {
  QAppColors get appColors => Theme.of(this).extension<QAppColors>()!;
}
