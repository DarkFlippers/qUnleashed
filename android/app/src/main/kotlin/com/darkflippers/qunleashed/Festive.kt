package com.darkflippers.qunleashed

import io.flutter.embedding.android.FlutterActivity

/// The entry point the festive icon's activity-alias launches.
///
/// Empty on purpose: the alias in `AndroidManifest.xml` carries
/// `targetActivity=".MainActivity"`, so everything the app does lives there.
/// The class has to exist for the alias to name - `basic_icon_switcher`
/// enables this alias and disables [MainActivity] when the user picks the
/// hat, and the launcher then starts the app under the festive icon.
class Festive : FlutterActivity()