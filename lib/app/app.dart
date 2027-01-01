import 'dart:async';

import 'package:flipperlib/flipperlib.dart' hide DateTime, File;
import 'package:flutter/material.dart';

import '../components/screen_recording.dart';
import '../pages/devices/controllers/device.dart';
import '../pages/devices/device_scope.dart';
import '../pages/option/app_update_scope.dart';
import '../pages/option/diagnostics_scope.dart';
import '../pages/option/server_scope.dart';
import '../services/app_update/controller.dart';
import '../services/guarded.dart';
import '../services/incoming_file/service.dart';
import '../services/localization/controller.dart';
import '../services/location/position_feed.dart';
import '../services/location/scope.dart';
import '../services/permissions/center.dart';
import '../services/permissions/scope.dart';
import '../services/servers.dart';
import '../services/telemetry/settings.dart';
import '../services/localization/l10n.dart';
import '../theme/snow/scope.dart';
import '../theme/snow/settings.dart';
import '../theme/snow/snowfall.dart';
import '../theme/theme.dart';
import 'rail_settings.dart';
import 'scroll_behavior.dart';
import 'shell.dart';

class QUnleashedApp extends StatefulWidget {
  const QUnleashedApp({
    super.key,
    required this.client,
    required this.diagnostics,
    required this.permissions,
    required this.positions,
    this.navigatorObservers = const [],
    this.device,
    this.appUpdate,
    this.rail,
    this.snow,
    this.incomingFiles,
    required this.servers,
  });

  /// The one the composition root resolved. Everything below is given this
  /// rather than reaching for the factory itself. ADR 0002.
  final FlipperClient client;

  /// The reporting switch `_initCore` built, on its way to the settings
  /// screen through [DiagnosticsScope]. `Telemetry` holds the same object and
  /// follows it; this is the half that draws it.
  final DiagnosticsSettings diagnostics;

  /// Which permissions were granted and which notices the user has put away,
  /// on its way to every surface that draws one through [PermissionScope].
  ///
  /// Built in `_initCore` rather than here, because the foreground service
  /// records two of them and runs in `widgetMain()` where this widget never
  /// exists. #351.
  final PermissionCenter permissions;

  /// The app's one position stream, on its way to the map through
  /// [PositionFeedScope]. The Flipper's GPS feed listens to the same object,
  /// which `bootstrapAmbientServices` hands it: one subscription is what lets
  /// the two share settings and a reopen reach the platform. #649.
  final PositionFeed positions;

  /// Watchers of every push and pop, which is how reporting learns which
  /// screen a transaction belongs to.
  ///
  /// Empty by default and empty in a build with no DSN. A `NavigatorObserver`
  /// rather than the SDK's own type, so this file takes a Flutter type and the
  /// import rule in ADR 0013 §2 stays a rule about one folder.
  ///
  /// Read once, when `MaterialApp` is built. `MaterialApp` is rebuilt on every
  /// theme and locale change, so this must be a value the composition root
  /// made once rather than one built here - a fresh observer per accent colour
  /// would start a new trace on each.
  final List<NavigatorObserver> navigatorObservers;

  /// The device controller the whole app reads, for a test that wants to
  /// supply its own. Built here when nobody does.
  final DeviceController? device;

  /// The app's own update check, on its way to Settings and the desktop rail
  /// through [AppUpdateScope].
  ///
  /// Not built here when absent, unlike [device]: `main()` builds it and calls
  /// `start()`, which reads preferences and starts a timer, and a widget test
  /// pumping the app has no use for either. Without one, nothing about updates
  /// is drawn.
  final AppUpdateController? appUpdate;

  /// Whether the side bar of a wide window shows its names, read by `main()`
  /// before the first frame. Built here when nobody does, unread - so a test
  /// pumping the app gets the default, the names shown.
  final RailSettings? rail;

  /// Whether snow falls in the holiday season, read by `_runApp` before the
  /// first frame.
  ///
  /// Not built here when absent, like [appUpdate]: without one no snow falls
  /// and Settings draws no switch for it. Built here, every widget test that
  /// pumps the app would run with snow from December 1 to January 14 and
  /// without it the rest of the year.
  final SnowSettings? snow;

  /// Files other apps open or share with this one, on their way to
  /// [AppShell]. Null in a test that opens none.
  final IncomingFiles? incomingFiles;

  /// The mirror-servers switch `_initCore` built, on its way to the Mirror
  /// servers screen through [ServerScope]. The installed `ServerRouter` reads
  /// the same object per request; this is the half that draws it.
  final ServerSettings servers;

  @override
  State<QUnleashedApp> createState() => _QUnleashedAppState();
}

class _QUnleashedAppState extends State<QUnleashedApp> {
  /// Owned here rather than by [AppShell], and held in state rather than
  /// built in [build] - ADR 0011.
  ///
  /// The `MaterialApp` below is rebuilt on every theme and locale change, so
  /// a controller constructed in `build` would be replaced on each accent
  /// colour, taking its subscriptions and its device with it.
  late final DeviceController _device =
      widget.device ?? DeviceController(client: widget.client);

  /// Held in state for the same reason as [_device].
  late final RailSettings _rail = widget.rail ?? RailSettings();

  @override
  void dispose() {
    // Only what this built. A controller handed in belongs to whoever handed
    // it over, and tearing down someone else's fixture from here is how a
    // test comes to fail in its teardown rather than its body.
    if (widget.rail == null) _rail.dispose();
    if (widget.device == null) {
      _device.dispose();
      // Moved up with the controller. Only reached when the app itself goes,
      // which on a phone is never - but it belongs wherever the controller
      // is, and it was in `AppShell.dispose` for the same reason.
      unawaited(guarded('[App] disconnecting', _device.client.disconnectAll));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = QAppThemeController.instance;
    final locales = QLocaleController.instance;
    return AnimatedBuilder(
      animation: Listenable.merge([controller, locales]),
      builder: (context, _) {
        return MaterialApp(
          onGenerateTitle: (context) => context.l10n.appTitle,
          debugShowCheckedModeBanner: false,
          locale: locales.locale,
          localizationsDelegates: L10n.localizationsDelegates,
          // Not `L10n.supportedLocales`: the framework resolves a device
          // language against the head of this list, and gen-l10n sorts it.
          // QLocaleController.resolutionOrder says what that cost.
          supportedLocales: QLocaleController.resolutionOrder,
          theme: buildAppTheme(controller.brightness, controller.accent),
          themeAnimationDuration: Duration.zero,
          navigatorObservers: widget.navigatorObservers,
          scrollBehavior: const AppScrollBehavior(),
          // `builder` wraps the Navigator, so a pushed route is inside this
          // scope as well as the shell is. Mounting it in `AppShell` put it
          // on route `/`, and a pushed route is that route's sibling.
          builder: (context, child) => DeviceScope(
            notifier: _device,
            child: DiagnosticsScope(
              notifier: widget.diagnostics,
              child: ServerScope(
                notifier: widget.servers,
                child: PermissionScope(
                  notifier: widget.permissions,
                  child: PositionFeedScope(
                    feed: widget.positions,
                    child: _withScreenRecording(
                      _withAppUpdate(_withSnow(child!)),
                    ),
                  ),
                ),
              ),
            ),
          ),
          home: AppShell(
            client: widget.client,
            rail: _rail,
            incomingFiles: widget.incomingFiles,
          ),
        );
      },
    );
  }

  /// Around what `MaterialApp` hands `builder` - the Navigator, in its
  /// `FocusScope` - so it falls over every route. [QUnleashedApp.snow] is set
  /// once, by `_runApp`, so whether this wraps [child] or not does not change
  /// under it.
  Widget _withSnow(Widget child) {
    final snow = widget.snow;
    if (snow == null) return child;
    return SnowScope(
      notifier: snow,
      child: Snowfall(settings: snow, child: child),
    );
  }

  Widget _withScreenRecording(Widget child) => ListenableBuilder(
    listenable: widget.diagnostics,
    builder: (context, child) =>
        ScreenRecording(on: widget.diagnostics.shareReplay, child: child!),
    child: child,
  );

  Widget _withAppUpdate(Widget child) {
    final appUpdate = widget.appUpdate;
    if (appUpdate == null) return child;
    return AppUpdateScope(notifier: appUpdate, child: child);
  }
}
