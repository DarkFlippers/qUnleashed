import 'package:basic_icon_switcher/basic_icon_switcher.dart';

import 'settings.dart';

/// Puts the launcher's icon to [icon] - the one call site for all six
/// targets.
///
/// [IconSwitcher.changeIcon] takes the per-platform argument and ignores the
/// rest, so one call feeds every platform: `iconName` is the key in
/// `CFBundleAlternateIcons` on iOS, `androidActivityAlias` the
/// activity-alias in the manifest, `webFaviconUrl` the favicon the web swaps,
/// `desktopIconAsset` the PNG the desktops load. [IconSwitcher.resetIcon] is
/// the only way back to the shipped icon, because what "back" means differs
/// per platform - iOS reverts the alternate icon, Android re-enables
/// MainActivity, the web restores the favicons it cached, the desktops clear
/// the window icon.
///
/// The desktops and the web are the temporary ones: Windows and Linux wear
/// the change only for the session, and the web only for the tab. macOS
/// writes the icon into the bundle, so it wears across relaunches by itself -
/// but `_runApp` calls this at every launch with the saved choice anyway,
/// which is what makes the Windows, Linux and web choices survive a relaunch
/// too. iOS and Android wear it either way.
Future<void> syncLauncherIcon(AppIcon icon) async {
  if (icon == AppIcon.unleashed) {
    await IconSwitcher.resetIcon();
    return;
  }
  await IconSwitcher.changeIcon(
    // The key in `CFBundleAlternateIcons` in `ios/Runner/Info.plist`, whose
    // `Festive@1x/@2x/@3x.png` files live in `ios/Runner/App Icons/`.
    iconName: 'Festive',
    // The fully qualified name of the activity-alias in
    // `android/app/src/main/AndroidManifest.xml`; its class, `Festive.kt`
    // next to `MainActivity.kt`, is empty because `targetActivity` is what
    // carries the app.
    androidActivityAlias: 'com.darkflippers.qunleashed.Festive',
    // Relative to `web/index.html`, which serves `web/` - the same way its
    // own `favicon.png` link is.
    webFaviconUrl: 'festive-favicon.png',
    // The PNG the desktops load through `rootBundle` and hand to the native
    // window icon - the same festive artwork on all three, because each
    // desktop now shapes it the way its own icon is shaped: macOS hands it
    // to `NSWorkspace`, and the system draws it with its own squircle and
    // glass; Linux and Windows draw what they are given, and the festive
    // artwork is rounded like the icons they ship.
    desktopIconAsset: 'assets/pic/app/app_icon_festive.png',
  );
}
