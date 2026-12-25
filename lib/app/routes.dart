import '../components/navigation.dart';
import '../pages/about/page.dart';
import '../pages/apps/data/apps_backend.dart';
import '../pages/apps/install_file/page.dart';
import '../pages/archive/incoming/page.dart';
import '../pages/archive/map/page.dart';
import '../pages/flibler/page.dart';
import '../pages/flibler/project/page.dart';
import '../pages/option/pages/flibler.dart';
import '../pages/option/pages/map.dart';
import '../pages/option/page.dart';
import '../pages/tools/key_dicts/key_dicts_page.dart';
import '../pages/tools/paint/editor/page.dart';
import '../pages/tools/plotter/page.dart';
import '../pages/tools/remote/desktop/page.dart';
import '../pages/devices/device_scope.dart';
import '../services/location/scope.dart';

/// Binds every cross-feature route to the page that implements it. This is the
/// only place that knows about all feature pages at once.
void registerAppRoutes() {
  registerRoute(
    AppRoute.remoteControl,
    (context, _) => RemoteControlPage(client: DeviceScope.clientOf(context)),
  );
  registerRoute(AppRoute.pixelEditor, (_, args) {
    final editor = args as PixelEditorArgs;
    return PaintPage(remotePath: editor.remotePath, client: editor.client);
  });
  registerRoute(AppRoute.plotter, (_, args) {
    final plot = args as PlotterArgs?;
    return PulsePlotterPage(initialBytes: plot?.bytes, initialName: plot?.name);
  });
  registerRoute(
    AppRoute.archiveMap,
    (context, _) => FlipperMapPage(
      client: DeviceScope.clientOf(context),
      positions: PositionFeedScope.of(context),
    ),
  );
  registerRoute(AppRoute.fliblerProject, (_, _) => const FliblerProjectPage());
  registerRoute(AppRoute.appSettings, (_, _) => const SettingsPage());
  registerRoute(AppRoute.mapSettings, (_, _) => const MapSettingsPage());
  registerRoute(AppRoute.about, (_, _) => const AboutPage());
  registerRoute(
    AppRoute.assemblerConsole,
    (_, _) => const AssemblerConsolePage(),
  );
  registerRoute(
    AppRoute.assemblerSettings,
    (_, args) => AssemblerSettingsPage(fromConsole: args == true),
  );
  registerRoute(AppRoute.keyDictionary, (_, args) {
    final dict = args as KeyDictionaryArgs;
    return KeyDictsPage(client: dict.client, open: dict.remotePath);
  });
  registerRoute(AppRoute.incomingFile, (_, args) {
    final file = args as IncomingFileArgs;
    return IncomingFilePage(
      client: file.client,
      localPath: file.localPath,
      category: file.category,
    );
  });
  registerRoute(AppRoute.installApp, (_, args) {
    final app = args as InstallAppArgs;
    final backend = AppsBackend.instance;
    return InstallFilePage(
      engine: backend.engine,
      catalog: backend.catalog,
      fileName: app.fileName,
      bytes: app.bytes,
    );
  });
}
