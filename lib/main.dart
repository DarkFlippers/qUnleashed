import 'dart:async';
import 'dart:io' show Platform, exit;

import 'package:flipperlib/flipperlib.dart';
import 'package:flutter/material.dart';

import 'app/app.dart';
import 'app/bootstrap.dart';
import 'app/linux_window_size.dart';
import 'app/rail_settings.dart';
import 'app/routes.dart';
import 'app/shutdown.dart';
import 'pages/windows_setup/setup_window.dart';
import 'services/app_update/app_version.dart';
import 'services/app_update/controller.dart';
import 'services/build_identity.dart';
import 'services/flipper_activity.dart';
import 'services/http/app_http.dart';
import 'services/windows_setup/controller.dart';
import 'services/windows_setup/installed_copy.dart';
import 'services/windows_setup/switches.dart';
import 'services/windows_setup/uninstall.dart';
import 'services/localization/controller.dart';
import 'services/assembler/controller.dart';
import 'services/connection/foreground_service.dart';
import 'services/guarded.dart';
import 'services/location/position_feed.dart';
import 'services/permissions/center.dart';
import 'services/permissions/permission.dart';
import 'services/permissions/probes.dart';
import 'services/storage/permissions.dart';
import 'services/home_widget/service.dart';
import 'services/home_widget/settings.dart';
import 'services/incoming_file/service.dart';
import 'services/logging.dart';
import 'services/servers.dart';
import 'services/telemetry/settings.dart';
import 'services/telemetry/telemetry.dart';
import 'theme/snow/settings.dart';
import 'theme/theme.dart';

bool _appRunning = false;

Future<void> main(List<String> args) async {
  final core = await _initCore();
  if (await _openSetupWindow(core, args)) return;
  await _runApp(core);
}

/// Windows only: the small window the app opens instead of itself. For the
/// uninstaller, which starts it with
/// [WindowsUninstallController.uninstallSwitch] ([_openUninstallWindow]); for
/// the app's own update, which starts the download with
/// [AppUpdateRequest.updateSwitch] ([_openUpdateWindow]); and for the one
/// Windows download, which unpacked it, the choice of what the download
/// does: install, update or reinstall, open the installed copy, or run
/// ([WindowsSetupController.offer]). Asked on every start, whatever is
/// installed: the download is the installer, and whoever starts it is
/// choosing. True when a window is up, which ends the process
/// or calls [_runApp] itself ("Just run").
///
/// Between `_initCore` and `_runApp`: after the theme and language are
/// loaded, which the window follows, and before the app's window and services
/// come up for a process that may only install or uninstall. `widgetMain()`
/// never reaches it. Never throws: what the download's half cannot read falls
/// through to the app, which is what the download started before this
/// existed.
Future<bool> _openSetupWindow(AppCore core, List<String> args) async {
  if (!Platform.isWindows) return false;
  if (args.contains(WindowsUninstallController.uninstallSwitch)) {
    await _openUninstallWindow(core, args);
    return true;
  }
  if (args.contains(AppUpdateRequest.updateSwitch)) {
    await _openUpdateWindow(core, args);
    return true;
  }
  var resized = false;
  try {
    final executable = Platform.resolvedExecutable;
    if (!await WindowsSetupController.offersSetup(executable)) return false;
    final stamp = await BuildIdentity.resolve();
    final current = AppVersion.ofBuild(stamp);
    final installed = await InstalledCopy.read();
    late final WindowsSetupController controller;
    final closeButton = CloseThrough('[Setup]', () => controller.cancel());
    controller = WindowsSetupController(
      executablePath: executable,
      installed: installed,
      version: current,
      onJustRun: () async {
        await fitWindowToApp();
        // The app's own shutdown takes the button over.
        await guarded(
          '[Setup] giving the close button back to the app',
          closeButton.release,
        );
        try {
          await _runApp(core);
        } catch (_) {
          // The app did not come up whole: on screen without its own
          // shutdown, or not at all. The X goes through Cancel again, which
          // at least sends what was reported - the failure among it.
          await guarded(
            '[Setup] routing the close button through Cancel',
            closeButton.install,
          );
          rethrow;
        }
      },
      quit: () => exitAfterReports(core.telemetry, '[Setup]'),
    );
    // Before the window shows, so it opens on the repair rather than on an
    // Open that would fail.
    await controller.checkInstalled();
    resized = true;
    await fitWindowToSetup();
    await _showSetupWindow(
      WindowsSetupPage(controller: controller, version: _versionLabel(stamp)),
      closeButton,
    );
    return true;
  } catch (e, st) {
    LogService.caught(
      '[Setup] could not tell what the download should do, running the '
      'app: ${LogService.describe(e, st)}',
    );
    if (resized) {
      await guarded(
        '[Setup] giving the window back to the app',
        fitWindowToApp,
      );
    }
    return false;
  }
}

/// The window the app's own update opens, at "Updating qUnleashed…", for the
/// installed copy that started this download with an [AppUpdateRequest].
///
/// Never the app: that copy is still open, waiting for this window, and one
/// more beside it - unpacked for this once, and removed when it exits - is
/// not an update. When the window cannot open, this process ends, and the
/// download tells the waiting app that no window is coming, which then says
/// the update failed. Once the window's first frame is drawn, which is when
/// the runner shows it, it takes the update from the app and runs the setup
/// ([WindowsSetupController.startUpdate]).
Future<void> _openUpdateWindow(AppCore core, List<String> args) async {
  final WindowsSetupController controller;
  try {
    final update = AppUpdateRequest.tryParse(args);
    if (update == null) {
      throw FormatException('an update request without all it needs', args);
    }
    final executable = Platform.resolvedExecutable;
    if (!await WindowsSetupController.offersSetup(executable)) {
      throw StateError('there is no setup beside $executable');
    }
    final stamp = await BuildIdentity.resolve();
    await fitWindowToSetup();
    controller = WindowsSetupController(
      executablePath: executable,
      // What is installed is the setup's to find: one more thing to read
      // here is one more way for the window not to open at all.
      installed: null,
      // Nothing to compare against: the update offers no choice.
      version: null,
      update: update,
      onJustRun: null,
      quit: () => exitAfterReports(core.telemetry, '[Setup]'),
    );
    await _showSetupWindow(
      WindowsSetupPage(controller: controller, version: _versionLabel(stamp)),
      CloseThrough('[Setup]', controller.cancel),
    );
  } catch (e, st) {
    // Warn: the update did not start. The app is told so by the download,
    // and says it failed; this is the record of why.
    LogService.warn(
      '[Setup] the update window did not open: ${LogService.describe(e, st)}',
    );
    await _flushReports(core, '[Setup]');
    exit(1);
  }
  await WidgetsBinding.instance.waitUntilFirstFrameRasterized;
  await guarded('[Setup] updating', controller.startUpdate);
}

/// This build's version for the window's header; null when it has none.
String? _versionLabel(BuildStamp stamp) =>
    AppVersion.ofBuild(stamp)?.label ??
    (stamp.version.isEmpty ? null : stamp.version);

/// Shows [page] in the setup window, then routes its close button through
/// [closeButton] - after `runApp`, which is what the button closes.
Future<void> _showSetupWindow(Widget page, CloseThrough closeButton) async {
  runApp(
    WindowsSetupApp(
      home: page,
      theme: QAppThemeController.instance,
      locales: QLocaleController.instance,
    ),
  );
  await guarded(
    '${closeButton.area} routing the close button through Cancel',
    closeButton.install,
  );
}

/// Sends what this process reported before it ends with no window to
/// destroy, which ending it would otherwise cut off. Bounded: the process is
/// on its way out regardless.
Future<void> _flushReports(AppCore core, String area) => guarded(
  '$area flush the reports',
  () => core.telemetry.closeForExit().timeout(const Duration(seconds: 2)),
);

/// The uninstall window, for the uninstaller that started this copy.
///
/// Never the app: someone who asked to uninstall is not shown the app
/// instead. When the window cannot open, this process ends, and the
/// uninstaller - which waits for [readySwitch]'s
/// file to go and sees it stay - uninstalls by itself. The file is deleted
/// once the window's first frame is drawn, which is when the runner shows it;
/// when the uninstaller has deleted it first, the window closes again.
Future<void> _openUninstallWindow(AppCore core, List<String> args) async {
  final uninstaller = WindowsUninstallController.uninstallerIn(args);
  final ready = WindowsUninstallController.readyFileIn(args);
  final WindowsUninstallController controller;
  try {
    // The uninstaller passes both. Without its path this window could only
    // say there is nothing to uninstall here, beside the stock uninstall
    // that goes on once the wait is over.
    if (ready != null && uninstaller == null) {
      throw StateError(
        'started with $readySwitch but no '
        '${WindowsUninstallController.uninstallerSwitch}',
      );
    }
    final stamp = await BuildIdentity.resolve();
    await fitWindowToSetup();
    controller = WindowsUninstallController(
      uninstaller: uninstaller,
      quit: () => exitAfterReports(core.telemetry, '[Uninstall]'),
    );
    await _showSetupWindow(
      WindowsUninstallPage(
        controller: controller,
        version: _versionLabel(stamp),
      ),
      CloseThrough('[Uninstall]', controller.cancel),
    );
  } catch (e, st) {
    // Warn: the user asked to uninstall and this window, which was to ask
    // how, is not there. The uninstaller carries on without it.
    LogService.warn(
      '[Uninstall] the uninstall window did not open, so the uninstaller '
      'goes on by itself: ${LogService.describe(e, st)}',
    );
    await _flushReports(core, '[Uninstall]');
    exit(1);
  }
  if (ready == null) return;
  await WidgetsBinding.instance.waitUntilFirstFrameRasterized;
  await controller.windowIsOpen(ready);
}

/// What `_initCore` built, for the two entry points that go on to use
/// different parts of it.
///
/// It was the client alone until reporting arrived. A record rather than a
/// second global, because the whole point of the switch living in an object is
/// that `_runApp` can hand it to the settings screen - and because CLAUDE.md's
/// standing warning is that anything assembled in `_runApp` does not exist in
/// `widgetMain()`. Assembling both here is what keeps the headless isolate
/// reporting at all.
typedef AppCore = ({
  FlipperClient client,
  Telemetry telemetry,
  PermissionCenter permissions,
  ServerSettings servers,
});

/// Entry point of the engine a home-screen widget starts while the app is not
/// running: the same isolate the activity later attaches to, minus the UI and
/// the ambient services. Only the link keeper comes up, so the cold session
/// survives the screen going dark. `promote` turns it into the full app.
@pragma('vm:entry-point')
Future<void> widgetMain() async {
  final core = await _initCore();
  // The centre goes in here too. CLAUDE.md's standing warning is that
  // anything assembled in `_runApp` does not exist on this path, and this
  // service is where two of the five permissions in #351 are answered - so a
  // centre wired only in `_runApp` would lose exactly the answers a cold
  // widget-started session produces.
  //
  // No observer is installed here and none should be: there is no screen to
  // update, and the activity that attaches later runs `_runApp`, which calls
  // `install()` on this same object.
  await BleForegroundService.instance.start(
    core.client,
    permissions: core.permissions,
  );
}

/// Everything that has to exist before there is a UI.
///
/// Nothing in here may reject. `main()` awaits it ahead of `runApp`, and
/// `widgetMain()` awaits it with no UI at all, so a throw is not a setting
/// that falls back - it is an app that never appears, on either entry point.
/// Every call below that touches the disk or a platform channel carries its
/// own catch for that reason: the three preference reads and the assembler's
/// status probe (#124), and the BLE log level inside `initialize`.
///
/// `LogService.initialize()` goes first so the rest have somewhere to report
/// to. Its own uncaught-error handlers are installed before anything it
/// awaits, so even a failure inside it is kept. `Telemetry.start` goes after
/// it for the other half of the same reason: the handlers Sentry chains to are
/// the ones it finds in the two error slots, so it has to find
/// `LogService`'s. ADR 0013 §2.
Future<AppCore> _initCore() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerAppRoutes();
  // Here rather than in `_runApp`, because `widgetMain()` never reaches it
  // and the headless isolate fetches too: a router wired in only one entry
  // point would leave the other routing blind. Never throws - the settings
  // load keeps their defaults when the store will not open, and constructing
  // the router touches nothing but memory.
  final servers = ServerSettings();
  await servers.load();
  AppHttp.serverRouter = ServerRouter(settings: servers);
  await LogService.initialize();
  await QAppThemeController.instance.loadThemeMode();
  await QLocaleController.instance.loadLocale();
  await AssemblerController.instance.loadSettings();
  // Both never throw, which is what lets them sit on a path that must not:
  // a store that will not open is an unanswered question, and `start` catches
  // its own init. Nothing is sent before the user has answered - ADR 0013 §1.
  // Here rather than in `_runApp` because the home-screen widget's isolate
  // never reaches `_runApp`, and a crash in a cold BLE session is one of the
  // failures this exists to catch.
  final telemetry = Telemetry(settings: DiagnosticsSettings());
  await telemetry.start();
  // The one place both entry points share, so the one place the client is
  // resolved: `widgetMain` hands it to the foreground service, and the home
  // widget serves taps with it on either path. Constructing it touches no
  // disk and no platform channel, so it does not need a catch of its own.
  final client = FlipperOneClient().get();
  // Here and not in `_runApp`, because `widgetMain()` never reaches `_runApp`
  // and the foreground service it starts answers two of these five
  // permissions. Constructing it touches no disk and no platform channel -
  // the probes are closures nothing has called yet - so it is safe on a path
  // that must never throw. #351.
  final permissions = PermissionCenter(probes: buildPermissionProbes(client));
  // The storage permission is answered deep inside `paths.dart`, on a path
  // the home-screen widget's isolate and a dozen unit tests also reach. A
  // sink rather than an import is what lets those paths stay unchanged.
  reportStoragePermissionTo(
    (outcome) => permissions.record(AppPermission.storage, outcome),
  );
  final core = (
    client: client,
    telemetry: telemetry,
    permissions: permissions,
    servers: servers,
  );
  HomeWidgetService.instance.install(
    client: client,
    promote: () => _runApp(core),
  );
  return core;
}

/// Puts the UI up around [core], the one `_initCore` assembled.
///
/// Taking it as a parameter rather than reading it back is what keeps the
/// comment above true: `promote` closes over the core its own `_initCore`
/// returned, so neither entry point resolves a second client and neither
/// starts the SDK twice.
Future<void> _runApp(AppCore core) async {
  if (_appRunning) return;
  _appRunning = true;
  final client = core.client;
  // Here and not in `_initCore`: it is for the UI alone, and `widgetMain()` -
  // which never reaches this - runs only on Android, where the check does
  // nothing anyway. Built unconditionally and asked whether it applies, so
  // the platform rule lives in one place (`AppUpdateController.start`).
  final appUpdate = AppUpdateController(activity: client.activity);
  // Read before the first frame, so a side bar the user folded does not open
  // and fold again at every launch. One read of a store `_initCore` has
  // already opened, and it never throws - `PrefsBackedSettings.load` keeps the
  // default when the store will not open.
  final rail = RailSettings();
  await rail.load();
  // Read before the first frame for the same reason: snow the user turned
  // off would otherwise fall until the read lands, at every launch.
  final snow = SnowSettings();
  await snow.load();
  // The one position stream the map and the Flipper's GPS feed both listen
  // to. Here and not in `_initCore`: `widgetMain()` answers no GPS request
  // and draws no map. Nothing opens until one of them listens. #649.
  final positions = PositionFeed();
  // Android only: files other apps open or share with this one. Here and not in
  // `_initCore`: there is no screen in `widgetMain()` to open one on.
  final incomingFiles = Platform.isAndroid ? IncomingFiles() : null;
  // Linux only: Windows and macOS put the window back in their runners,
  // before Dart runs. Bounded for the reason `LinuxWindowSize.restore` gives.
  final windowSize = Platform.isLinux ? LinuxWindowSize() : null;
  if (windowSize != null) {
    await guarded(
      '[Window] putting the window size back',
      () => windowSize.restore().timeout(const Duration(seconds: 2)),
    );
    windowSize.install();
  }
  // Wrapped rather than wrapping inside `app.dart`, so the file that builds
  // the UI still names no Sentry type - §2's import rule - and so the recorder
  // has one stable mount point above every route.
  //
  // Not for the reason this comment used to give. It claimed the placement
  // kept `MaterialApp`'s theme and locale rebuilds from running through the
  // wrapper; above `MaterialApp` the wrapper instead depends on the **root**
  // `MediaQueryData`, which changes on every frame of a keyboard show or hide
  // and every resize frame - strictly more often than a theme change. The work
  // either way is one status allocation and a compare, so the efficiency claim
  // was both wrong and immaterial; it is written down so nobody optimises
  // toward it.
  //
  // `Telemetry.wrap` hands back the child untouched when there is no DSN.
  runApp(
    core.telemetry.wrap(
      QUnleashedApp(
        client: client,
        diagnostics: core.telemetry.settings,
        permissions: core.permissions,
        positions: positions,
        navigatorObservers: core.telemetry.navigatorObservers,
        appUpdate: appUpdate,
        rail: rail,
        snow: snow,
        incomingFiles: incomingFiles,
        servers: core.servers,
      ),
    ),
  );
  bootstrapAmbientServices(core.permissions, positions);
  // After the first frame is queued, so a slow network is never in front of
  // the window appearing. `start` never throws; `guarded` is for the label.
  unawaited(guarded('[AppUpdate] first check', appUpdate.start));
  // Here and not in _initCore: widgetMain() never reaches _runApp and has no
  // window to hook, and _initCore must never throw. See AppShutdown.
  await AppShutdown(
    client,
    core.telemetry,
    keepWindowSize: windowSize?.keep,
  ).install();
  await HomeWidgetSettings.instance.sync();
}
