// How a layout-fit case pumps what it measures.
//
// Most fit tests carried the same block: an empty tree, `sizeView`, and a
// `MaterialApp` in the app's theme with the text scaler in its `builder`. The
// empty tree is the line easiest to drop: a copy without it stays green, and
// a case that measures on past an overflow - a bisection, a sweep - stops
// seeing the next one. Not every copy said why. #468.
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/localization/controller.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/theme/theme.dart';

import 'view_size.dart';

/// The app's dark theme on its default accent, which the fit cases render in.
///
/// Built once a platform: `ThemeData`'s constructor is not cheap, and every
/// case would pay it again for the same answer. It holds the platform it was
/// built on, so one for all of them gave a desktop case the phone's scroll bars
/// and density, or the other way round, by which of them ran first.
ThemeData get fitTheme => _fitThemes[defaultTargetPlatform] ??= buildAppTheme(
  Brightness.dark,
  const Color(0xFFCC241D),
);
final Map<TargetPlatform, ThemeData> _fitThemes = {};

/// Pumps [home] in [fitTheme] at [textScale], in a [window]-sized view,
/// starting from an empty tree.
///
/// **From an empty tree every time.** A `RenderFlex` reports its overflow once
/// per render object - `_overflowReportNeeded` in
/// `DebugOverflowIndicatorMixin` goes false after the first report and only
/// `reassemble` sets it back - and `pumpWidget` updates the existing elements
/// rather than rebuilding them. Without the empty tree, a second overflowing
/// size in the same case throws nothing and reads as a pass.
/// `device_header_fit_test.dart` found that by measuring: its sweep came back
/// non-monotonic.
///
/// [window] goes through `sizeView`, so it is the window and `MediaQuery`
/// both. Null keeps the view the case already has.
///
/// Localized, at [locale] or the binding's: `context.l10n` falls back to the
/// global locale without a scope, so a locale sweep with no delegates runs in
/// English every time, unless [speak] has set it. [locale] does not reach what
/// reads the global `l10n`, which needs [speak] as well. A widget that takes its
/// strings as arguments never reads the delegates.
///
/// The scaler goes in `MaterialApp.builder`, above every route. A harness that
/// needs that slot for something else - `firmware_card_fit_test.dart`, whose
/// `wrapWithDevice` puts `DeviceScope` there - cannot use this and pumps the
/// empty tree itself.
Future<void> pumpFresh(
  WidgetTester tester, {
  required Widget home,
  Size? window,
  double textScale = 1,
  Locale? locale,
}) async {
  await tester.pumpWidget(const SizedBox.shrink());
  if (window != null) sizeView(tester, window);
  await tester.pumpWidget(
    MaterialApp(
      theme: fitTheme,
      locale: locale,
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: home,
    ),
  );
}

/// Runs the app in [locale] until the test ends, for what reads the global
/// `l10n` and for a tree with no delegates. It writes to the preferences, which
/// the caller has to have mocked.
Future<void> speak(Locale locale) async {
  addTearDown(() => QLocaleController.instance.setLocale(null));
  await QLocaleController.instance.setLocale(locale);
  expect(l10nGlobal.localeName, locale.languageCode);
}
