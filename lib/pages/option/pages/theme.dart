import 'package:flutter/material.dart';

import '../../../components/cardlist.dart';
import '../../../components/theme_swatch.dart';
import '../../../services/guarded.dart';
import '../../../services/localization/l10n.dart';
import '../../../theme/icon/launcher.dart';
import '../../../theme/icon/scope.dart';
import '../../../theme/icon/settings.dart';
import '../../../theme/snow/scope.dart';
import '../../../theme/snow/settings.dart';
import '../../../theme/theme.dart';

/// The theme settings screen, one control per axis.
///
/// The theme is a pair of independent axes - brightness and accent. The
/// screen opens with the two automatic sources, each its own switch: on
/// follows the source, off freezes the value it was answering with as a
/// manual one, so turning a switch off never throws the current theme away.
/// Under them come the presets - split balls, a tap the one place that moves
/// both axes at once, followed by two brightness-only balls that move the
/// brightness axis alone so a hand-picked accent can sit over dark or light -
/// and the accent, as filled balls. A manual tap on either axis clears the
/// matching preset ball, because a pair of axes no preset draws must not
/// leave a preset selected -
/// [QAppThemeController.matchesPreset] is the single place that decides it.
class ThemeSettingsPage extends StatelessWidget {
  const ThemeSettingsPage({super.key});

  // The two firmware colours, spelled out because the preset balls and the
  // manual accent balls are built from them.
  static const _flipperRed = Color(0xFFCC241D);
  static const _flipperOrange = Color(0xFFFF8200);

  // The card colour of each brightness, so a preset ball's light or dark
  // half is the surface that brightness actually paints.
  static const _darkSurface = Color(0xFF151515);
  static const _lightSurface = Color(0xFFFFFFFF);

  /// The four preset balls: light or dark over orange or red. The order
  /// follows the firmwares - Unleashed red, Official orange.
  static const _presets = <({QBrightness brightness, Color accent})>[
    (brightness: QBrightness.light, accent: _flipperOrange),
    (brightness: QBrightness.light, accent: _flipperRed),
    (brightness: QBrightness.dark, accent: _flipperOrange),
    (brightness: QBrightness.dark, accent: _flipperRed),
  ];

  /// The two brightness-only balls that follow the four preset balls: the
  /// dark and the light surface, each drawn over the accent the theme is
  /// answering with right now - a preview of the pair a tap would leave. A
  /// tap moves the brightness axis and nothing else, which is the one control
  /// that does next to the presets: a hand-picked accent over dark or light
  /// has no preset ball to ride on.
  static List<({QBrightness brightness, Color surface, String label})>
  _brightnessChoices(L10n s) => [
    (
      brightness: QBrightness.dark,
      surface: _darkSurface,
      label: s.themeBrightnessDark,
    ),
    (
      brightness: QBrightness.light,
      surface: _lightSurface,
      label: s.themeBrightnessLight,
    ),
  ];

  /// The manual accent balls: the two firmware colours first - they are the
  /// app's own identity - then every Material primary, so a hand-picked
  /// accent is not limited to what the firmwares happen to ship.
  static List<({Color accent, String label})> _accentChoices(L10n s) => [
    (accent: _flipperRed, label: s.themeAccentRed),
    (accent: _flipperOrange, label: s.themeAccentOrange),
    for (final color in Colors.primaries)
      (accent: color, label: _materialColorNames[color.toARGB32()] ?? 'Color'),
  ];

  /// Names for [Colors.primaries], keyed by ARGB - `MaterialColor` has no
  /// name of its own, and a screen reader needs more than a hex value. The
  /// two firmware colours are not in here: they are named in l10n and sit
  /// ahead of the palette, so a screen reader hears the same pair first.
  static const Map<int, String> _materialColorNames = {
    0xFFF44336: 'Red',
    0xFFE91E63: 'Pink',
    0xFF9C27B0: 'Purple',
    0xFF673AB7: 'Deep purple',
    0xFF3F51B5: 'Indigo',
    0xFF2196F3: 'Blue',
    0xFF03A9F4: 'Light blue',
    0xFF00BCD4: 'Cyan',
    0xFF009688: 'Teal',
    0xFF4CAF50: 'Green',
    0xFF8BC34A: 'Light green',
    0xFFCDDC39: 'Lime',
    0xFFFFEB3B: 'Yellow',
    0xFFFFC107: 'Amber',
    0xFFFF9800: 'Orange',
    0xFFFF5722: 'Deep orange',
    0xFF795548: 'Brown',
    0xFF9E9E9E: 'Grey',
    0xFF607D8B: 'Blue grey',
  };

  /// What a screen reader announces for a preset ball: the pair of axes it
  /// sets, brightness first because that is the upper-left half.
  static String _presetLabel(
    L10n s,
    ({QBrightness brightness, Color accent}) preset,
  ) {
    final brightness = preset.brightness == QBrightness.dark
        ? s.themeBrightnessDark
        : s.themeBrightnessLight;
    final accent = preset.accent == _flipperRed
        ? s.themeAccentRed
        : s.themeAccentOrange;
    return '$brightness, $accent';
  }

  /// `guarded`, for the reason `DiagnosticsSettingsPage._toggles` gives: the
  /// switch and the row both drop the future, and `persistSetting` not
  /// rejecting is not something to depend on.
  static Future<void> _setSnow(SnowSettings snow, bool next) => guarded(
    '[Theme] turning snow ${next ? 'on' : 'off'}',
    () => snow.setEnabled(next),
  );

  /// `guarded`, for the reason `_setSnow` gives: both tap paths drop the
  /// future. It also syncs the launcher, because both are places a user
  /// changes the icon and the desktops and the web wear the change only for
  /// the session - the sync belongs with the write, not only with the next
  /// launch.
  static Future<void> _pickIcon(IconSettings icon, AppIcon next) =>
      guarded('[Theme] picking the app icon', () async {
        await icon.pickIcon(next);
        await syncLauncherIcon(next);
      });

  /// `guarded`, for the reason `_setSnow` gives. On means the season is
  /// checked at the tap, so the sync runs with whatever the season wears -
  /// off leaves the icon where it is and re-syncing it is a no-op the
  /// platforms already answer.
  static Future<void> _setAutoSeason(IconSettings icon, bool next) => guarded(
    '[Theme] turning the seasonal icon ${next ? 'on' : 'off'}',
    () async {
      await icon.setAutoSeason(next);
      await syncLauncherIcon(icon.icon);
    },
  );

  Widget _snowTile(BuildContext context, SnowSettings snow) {
    return _switchRow(
      context,
      title: context.l10n.themeSnow,
      subtitle: context.l10n.themeSnowSubtitle,
      value: snow.enabled,
      onToggle: () => _setSnow(snow, !snow.enabled),
    );
  }

  /// The preview image each entry of the picker draws. The picker itself is
  /// [_iconPicker]; the paths sit beside it because only the picker reads
  /// them.
  static const Map<AppIcon, String> _iconPreviews = {
    AppIcon.unleashed: 'assets/pic/app/app_icon_unleashed.png',
    AppIcon.festive: 'assets/pic/app/app_icon_festive.png',
  };

  /// The icon picker: every icon the app can wear, each as its preview image
  /// and nothing else. Tapping one makes it the worn icon, and the worn one
  /// carries the ring - the same selection mark the ball sections above use,
  /// so the page reads as one set of controls.
  ///
  /// The picker is the full selector and works independently of the switch:
  /// it lists every icon whatever the switch says or whatever the season is,
  /// and a tap wears the icon and turns the switch below itself off - a
  /// manual choice ends the season's deciding. The switch is what states
  /// the automatic in words; the picker is what the planned variants will be
  /// picked from.
  Widget _iconPicker(BuildContext context, IconSettings icon) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: kGroupedHorizontalPadding,
      ),
      child: GroupedCard(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Wrap(
            alignment: WrapAlignment.start,
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final entry in AppIcon.values)
                _IconChoice(
                  key: ValueKey('icon-choice-${entry.wire}'),
                  asset: _iconPreviews[entry]!,
                  selected: icon.icon == entry,
                  semanticLabel: entry == AppIcon.festive
                      ? context.l10n.themeIconFestive
                      : context.l10n.themeIconUnleashed,
                  onTap: () => _pickIcon(icon, entry),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// The "Holiday icon" switch row, below the picker. Its value is whether
  /// the clock decides the icon: on - the default - every launch puts the
  /// icon to the date, the hat through the winter and the shipped icon
  /// outside it, and the tap decides at once instead of at the next launch;
  /// off, the worn icon is frozen as a manual choice and only the picker
  /// moves it. A tap in the picker turns the switch itself off.
  Widget _iconTile(BuildContext context, IconSettings icon) {
    return _switchRow(
      context,
      title: context.l10n.themeIcon,
      subtitle: context.l10n.themeIconSubtitle,
      value: icon.autoSeason,
      onToggle: () => _setAutoSeason(icon, !icon.autoSeason),
    );
  }

  Widget _row(
    BuildContext context, {
    required String title,
    required String subtitle,
    required Widget trailing,
  }) {
    final colors = context.appColors;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 14,
                  height: 1.2,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: TextStyle(
                  color: colors.textMuted,
                  fontSize: 12,
                  height: 1.2,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        trailing,
      ],
    );
  }

  /// A settings row with a trailing [Switch]: the title and subtitle every
  /// other row on this page uses, and the switch that says on/off. The holder
  /// - a `GroupedCardList` - takes the row's tap, so tapping anywhere toggles
  /// as much as tapping the switch itself.
  ///
  /// Both tap paths run [onToggle], which reads the live setting. The
  /// [Switch]'s own `next` is deliberately not used: a tap that arrives
  /// before the frame after the previous one reads a switch still holding the
  /// old value, and answering it with that value re-sets an axis the setter
  /// already moved - the early return eats the tap, and a switch whose frames
  /// are slow enough to feel answers every other tap. One closure for both
  /// paths keeps the two from disagreeing.
  Widget _switchRow(
    BuildContext context, {
    required String title,
    required String subtitle,
    required bool value,
    required VoidCallback onToggle,
  }) {
    return _row(
      context,
      title: title,
      subtitle: subtitle,
      trailing: Switch(
        value: value,
        activeThumbColor: context.appColors.accent,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        onChanged: (_) => onToggle(),
      ),
    );
  }

  /// A titled card holding a wrapped row of balls, the shape both ball
  /// sections take. The title is drawn the way every other section's is -
  /// the same constants [GroupedCardList] uses - so the page reads as one
  /// list of cards whichever kind each card is.
  Widget _ballSection(
    BuildContext context, {
    required String title,
    required List<Widget> balls,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: kGroupedHorizontalPadding,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: kGroupedTitlePadding,
            child: Text(
              title,
              style: TextStyle(
                fontSize: kGroupedTitleSize,
                fontWeight: kGroupedTitleWeight,
                color: context.appColors.textSecondary,
              ),
            ),
          ),
          GroupedCard(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Wrap(
                alignment: WrapAlignment.start,
                spacing: 4,
                runSpacing: 4,
                children: balls,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _presetsSection(BuildContext context, QAppThemeController controller) {
    final l10n = context.l10n;
    // A pair of axes a standard preset draws rings that preset's ball, and
    // only that one - the brightness-only balls below stay unlit while one of
    // the four matches, so exactly one ball ever carries the ring.
    final presetMatched = _presets.any(
      (preset) => controller.matchesPreset(
        brightness: preset.brightness,
        accent: preset.accent,
      ),
    );
    return _ballSection(
      context,
      title: l10n.themePresetsTitle,
      balls: [
        for (final preset in _presets)
          ThemeSwatch(
            top: preset.brightness == QBrightness.dark
                ? _darkSurface
                : _lightSurface,
            bottom: preset.accent,
            selected: controller.matchesPreset(
              brightness: preset.brightness,
              accent: preset.accent,
            ),
            semanticLabel: _presetLabel(l10n, preset),
            onTap: () => guarded(
              '[Theme] applying a preset',
              () => controller.applyPreset(
                brightness: preset.brightness,
                accent: preset.accent,
              ),
            ),
          ),
        for (final (:brightness, :surface, :label) in _brightnessChoices(l10n))
          ThemeSwatch(
            top: surface,
            // The accent half previews the colour the theme answers with
            // right now, so the ball shows the pair the tap would leave.
            bottom: controller.accent,
            selected:
                !presetMatched && controller.brightnessChoice == brightness,
            semanticLabel: label,
            onTap: () => guarded(
              '[Theme] setting the brightness',
              () => controller.setBrightness(brightness),
            ),
          ),
      ],
    );
  }

  Widget _autoSection(BuildContext context, QAppThemeController controller) {
    final l10n = context.l10n;
    // One closure per axis, for both tap paths - the row's and the switch's -
    // so they cannot disagree, and it toggles the live axis rather than the
    // value a stale switch widget would compute. See `_switchRow`.
    VoidCallback toggle(_AutoAxis axis) =>
        () => _setAuto(controller, axis, !_isAuto(controller, axis));
    return GroupedCardList<_AutoAxis>(
      title: l10n.themeAutoTitle,
      items: _AutoAxis.values,
      // Tapping the row toggles its switch, the same as tapping the switch
      // itself - the holder takes the row's tap.
      onTap: toggle,
      itemBuilder: (context, axis) => _switchRow(
        context,
        title: axis == _AutoAxis.accent
            ? l10n.themeModeFirmware
            : l10n.themeModeSystem,
        subtitle: axis == _AutoAxis.accent
            ? l10n.themeModeFirmwareSubtitle
            : l10n.themeModeSystemSubtitle,
        value: _isAuto(controller, axis),
        onToggle: toggle(axis),
      ),
    );
  }

  /// Whether [axis] is answering to its automatic source right now: the
  /// accent to the firmware, the brightness to the platform.
  static bool _isAuto(QAppThemeController controller, _AutoAxis axis) =>
      axis == _AutoAxis.accent
      ? controller.accentChoice.color == null
      : controller.brightnessChoice == QBrightness.system;

  /// Puts [axis] on automatic ([follow]) or off it. Off freezes the value the
  /// source was answering with as a manual one - the accent keeps the colour
  /// the firmware was giving it, the brightness keeps the dark/light the
  /// platform was giving it - so turning a switch off never throws the
  /// current theme away. Both setters early-return on an unchanged axis, so
  /// flipping the same way twice is a no-op. `guarded`, for the reason
  /// `_setSnow` gives: the switch and the row both drop the future.
  static void _setAuto(
    QAppThemeController controller,
    _AutoAxis axis,
    bool follow,
  ) {
    switch (axis) {
      case _AutoAxis.accent:
        guarded(
          follow
              ? '[Theme] following the firmware accent'
              : '[Theme] freezing the accent',
          () => follow
              ? controller.setAccent(null)
              : controller.setAccent(controller.accent),
        );
      case _AutoAxis.brightness:
        guarded(
          follow
              ? '[Theme] following the system brightness'
              : '[Theme] freezing the brightness',
          () => follow
              ? controller.setBrightness(QBrightness.system)
              : controller.setBrightness(
                  controller.brightness == Brightness.dark
                      ? QBrightness.dark
                      : QBrightness.light,
                ),
        );
    }
  }

  Widget _accentSection(BuildContext context, QAppThemeController controller) {
    return _ballSection(
      context,
      title: context.l10n.themeAccentTitle,
      balls: [
        for (final (:accent, :label) in _accentChoices(context.l10n))
          ThemeSwatch(
            top: accent,
            bottom: accent,
            // Compared by value: the palette hands over `MaterialColor`s
            // and the controller stores plain `Color`s, and `Color`'s `==`
            // checks runtime types first.
            selected:
                controller.accentChoice.color?.toARGB32() == accent.toARGB32(),
            semanticLabel: label,
            onTap: () => guarded(
              '[Theme] picking an accent',
              () => controller.setAccent(accent),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = QAppThemeController.instance;
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final colors = context.appColors;
        // Null in a test that built no settings, and then there is no switch
        // to draw - see `SnowScope`.
        final snow = SnowScope.maybeOf(context);
        final icon = IconScope.maybeOf(context);
        return Scaffold(
          backgroundColor: colors.background,
          appBar: AppBar(
            title: Text(context.l10n.settingsThemeTitle),
            backgroundColor: colors.background,
            surfaceTintColor: colors.transparent,
          ),
          body: ListView(
            padding: const EdgeInsets.symmetric(vertical: 10),
            children: [
              _autoSection(context, controller),
              const SizedBox(height: 10),
              _presetsSection(context, controller),
              const SizedBox(height: 10),
              _accentSection(context, controller),
              if (snow != null) ...[
                const SizedBox(height: 10),
                GroupedCardList<SnowSettings>(
                  items: [snow],
                  onTap: (snow) =>
                      () => _setSnow(snow, !snow.enabled),
                  itemBuilder: _snowTile,
                ),
              ],
              if (icon != null) ...[
                const SizedBox(height: 10),
                _iconPicker(context, icon),
                // The switch is a separate card below the picker, at the gap
                // one card in a list keeps from the next - they are one group
                // saying the same thing twice.
                const SizedBox(height: kGroupedGap),
                GroupedCardList<IconSettings>(
                  items: [icon],
                  onTap: (icon) =>
                      () => _setAutoSeason(icon, !icon.autoSeason),
                  itemBuilder: _iconTile,
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// One entry in the icon picker: the icon's preview image, tappable to make
/// it the worn icon, ringed once worn. The picture is the whole label - a
/// name beside it would be redundant - so a screen reader gets the name
/// through [semanticLabel], and the entry reads as a radio's checked member
/// through `checked`.
///
/// The ring is a transparent border while unchosen and the accent's while
/// chosen, so the tap's frame never moves the picture sideways. The preview,
/// the ring's gap and the ring itself fill the touch square exactly:
/// [Image.asset]'s picture is [_previewSize], and the border and its padding
/// bring the whole to [_touchTarget].
class _IconChoice extends StatelessWidget {
  const _IconChoice({
    super.key,
    required this.asset,
    required this.selected,
    required this.onTap,
    required this.semanticLabel,
  });

  /// The preview image's asset path, declared under `assets/pic/app/`.
  final String asset;

  /// Whether this is the icon the launcher wears now.
  final bool selected;

  final VoidCallback onTap;

  /// What a screen reader announces for this entry.
  final String semanticLabel;

  /// M3 foundations: at least 48dp of touch target whatever the drawn
  /// preview is. 44 + 2 * (1 + 2.5) + 2 * 2.5 = 56.
  static const double _touchTarget = 56;
  static const double _previewSize = 44;
  static const double _ringStroke = 2.5;
  static const double _ringGap = 1;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: selected,
      button: true,
      label: semanticLabel,
      child: InkResponse(
        onTap: onTap,
        radius: _touchTarget / 2,
        child: SizedBox.square(
          dimension: _touchTarget,
          child: Center(
            child: Container(
              padding: const EdgeInsets.all(_ringGap + _ringStroke),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: selected ? colors.accent : colors.transparent,
                  width: _ringStroke,
                ),
              ),
              child: Image.asset(
                asset,
                width: _previewSize,
                height: _previewSize,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Which axis an automatic row's switch answers for. The two rows are
/// independent - both can be on at once - so each is its own switch, not two
/// states of one group.
enum _AutoAxis { accent, brightness }
