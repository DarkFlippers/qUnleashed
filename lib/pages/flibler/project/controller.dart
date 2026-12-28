import '../../../services/flipper_activity.dart';
import '../../../services/guarded.dart';
import '../../../services/localization/l10n.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dartufbt/dartufbt.dart';
import 'package:flipperlib/flipperlib.dart' hide File;
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../services/logging.dart';
import '../../../services/settings/persist.dart';
import '../../../services/storage/picker_memory.dart';

import '../../../components/codec/fap/info.dart';
import '../../../services/progress_throttle.dart';
import '../../../services/assembler/build_service.dart';
import '../../../services/assembler/controller.dart';
import 'build_failure.dart';
import 'git_source.dart';

enum FliblerSourceKind { folder, repository }

const String kFliblerAppsRoot = '/ext/apps';
const String kFliblerFallbackCategory = 'Tools';
const String kFliblerRecentPrefsKey = 'flibler_recent_sources';
const int kFliblerRecentLimit = 50;

class FliblerRecentSource {
  const FliblerRecentSource({
    required this.kind,
    required this.value,
    this.name = '',
  });

  final FliblerSourceKind kind;
  final String value;
  final String name;

  static FliblerRecentSource? decode(String raw) {
    try {
      final map = jsonDecode(raw);
      if (map is! Map<String, dynamic>) return null;
      final value = map['value'];
      if (value is! String || value.isEmpty) return null;
      return FliblerRecentSource(
        kind: map['kind'] == 'folder'
            ? FliblerSourceKind.folder
            : FliblerSourceKind.repository,
        value: value,
        name: map['name'] is String ? map['name'] as String : '',
      );
    } catch (_) {
      return null;
    }
  }

  String encode() => jsonEncode({
    'kind': kind == FliblerSourceKind.folder ? 'folder' : 'repository',
    'value': value,
    'name': name,
  });
}

/// Compiles a project folder into its apps, as
/// [AssemblerBuildService.buildProject] does.
typedef FliblerBuild = Future<List<FapBuildResult>> Function({
  required Directory root,
});

class FliblerProjectController extends ChangeNotifier {
  FliblerProjectController({FlipperClient? client, FliblerBuild? buildProject})
    : _client = client ?? FlipperOneClient().get(),
      _buildProject = buildProject ?? AssemblerBuildService.buildProject;

  static final FliblerProjectController instance = FliblerProjectController();

  final FlipperClient _client;

  /// Compiles a project folder: [AssemblerBuildService.buildProject], or a
  /// test's stand-in, since the real one needs a deployed toolchain.
  final FliblerBuild _buildProject;
  final AssemblerController _assembler = AssemblerController.instance;

  FliblerSourceKind _kind = FliblerSourceKind.folder;
  String _folderPath = '';
  String _repoUrl = '';
  Directory? _appDir;
  FlipperApplication? _app;
  FlipperImage? _icon;
  List<FapBuildResult> _built = const [];
  FapInfo? _builtInfo;
  List<FliblerRecentSource> _recent = const [];
  String? _error;
  FliblerBuildFailure? _buildFailure;
  String? _installedPath;
  bool _loading = false;
  bool _uploading = false;
  double _uploadProgress = 0;

  FliblerSourceKind get kind => _kind;
  String get folderPath => _folderPath;
  String get repoUrl => _repoUrl;
  FlipperApplication? get app => _app;
  FlipperImage? get icon => _icon;
  List<FapBuildResult> get built => _built;
  FapInfo? get builtInfo => _builtInfo;
  List<FliblerRecentSource> get recent => _recent;

  /// What [app] was built into, out of everything the project builds: its
  /// embedded plugins come before it in [built]. Null until a build succeeds.
  FapBuildResult? get result =>
      _built.where((result) => result.app?.appid == _app?.appid).firstOrNull;
  String? get error => _error;

  /// The last build's failure, whole: the screen shows it as a card rather
  /// than as [error]'s one line.
  FliblerBuildFailure? get buildFailure => _buildFailure;
  String? get installedPath => _installedPath;
  bool get loading => _loading;
  bool get uploading => _uploading;
  double get uploadProgress => _uploadProgress;
  AssemblerController get assembler => _assembler;

  bool get busy => _assembler.busy || _uploading || _loading;

  bool get canLoad =>
      !busy &&
      (_kind == FliblerSourceKind.folder
          ? _folderPath.isNotEmpty
          : _repoUrl.trim().isNotEmpty);

  bool get deviceReady =>
      _client.isConnected && _client.mode == FlipperMode.rpc;

  bool get canBuild => !busy && _appDir != null;

  File? get fap => result?.fap;

  /// Artifacts that belong on the SD card: an embedded plugin has no path of
  /// its own, it already sits inside the assets of its app.
  List<FapBuildResult> get deployable => _built
      .where((result) => result.distPath != null && result.fap != null)
      .toList();

  String get targetPath {
    final main = result;
    if (main?.distPath != null) return '/ext/${main!.distPath}';
    final app = _app;
    if (app == null) return '';
    final category = app.fapCategory.isEmpty
        ? kFliblerFallbackCategory
        : app.fapCategory;
    return '$kFliblerAppsRoot/$category/${app.appid}.fap';
  }

  void setKind(FliblerSourceKind value) {
    if (_kind == value) return;
    _kind = value;
    _forget();
    notifyListeners();
  }

  void setFolder(String path) {
    _folderPath = path;
    _kind = FliblerSourceKind.folder;
    _forget();
    notifyListeners();
    // The folder picker remembers what it picked by itself. This is for the
    // other way here, a folder chosen from the recent list, so that the
    // picker opens where the user is working now and not where they last
    // browsed to.
    unawaited(
      guarded(
        '[Flibler] remember last folder',
        () => rememberPickerFolder(PickerPlace.flibler, path),
      ),
    );
  }

  void setRepo(String url) {
    if (_repoUrl == url) return;
    _repoUrl = url;
    _kind = url.trim().isEmpty && _folderPath.isNotEmpty
        ? FliblerSourceKind.folder
        : FliblerSourceKind.repository;
    _forget();
    notifyListeners();
  }

  void _forget() {
    _appDir = null;
    _app = null;
    _icon = null;
    _built = const [];
    _builtInfo = null;
    _installedPath = null;
    _error = null;
    _buildFailure = null;
  }

  /// Never throws: the page asks for the list when it opens and has nothing to
  /// say about a failure. Without it the page works, only shorter. #224
  Future<void> loadRecent() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getStringList(kFliblerRecentPrefsKey) ?? const [];
      _recent = [for (final entry in raw) ?FliblerRecentSource.decode(entry)];
    } catch (e) {
      LogService.warn('[Flibler] recent projects unreadable: $e');
      return;
    }
    notifyListeners();
  }

  Future<void> removeRecent(FliblerRecentSource entry) async {
    _recent = _recent.where((e) => e.value != entry.value).toList();
    notifyListeners();
    await _saveRecent();
  }

  Future<void> _saveRecent() async {
    await persistSetting(
      kFliblerRecentPrefsKey,
      (prefs) => prefs.setStringList(kFliblerRecentPrefsKey, [
        for (final entry in _recent) entry.encode(),
      ]),
    );
  }

  Future<void> _rememberSource() async {
    final app = _app;
    if (app == null) return;
    final entry = FliblerRecentSource(
      kind: _kind,
      value: _kind == FliblerSourceKind.folder ? _folderPath : _repoUrl.trim(),
      name: app.name.isEmpty ? app.appid : app.name,
    );
    if (entry.value.isEmpty) return;
    _recent = [
      entry,
      ..._recent.where((e) => e.value != entry.value),
    ].take(kFliblerRecentLimit).toList();
    notifyListeners();
    await _saveRecent();
  }

  /// Resolves the source, so the app it holds can be shown before a build:
  /// a local folder is read as is, a repository is cloned first.
  Future<bool> loadProject() async {
    if (!canLoad) return false;
    _loading = true;
    _forget();
    notifyListeners();

    try {
      final root = await _resolveSource();
      final appDir = AssemblerBuildService.findAppDir(root);
      if (appDir == null) {
        throw GitSourceException(l10n.fliblerErrorNoManifest(root.path));
      }
      _appDir = appDir;
      _readApp(appDir);
      _assembler.logger.info(
        'Loaded ${_app!.name.isEmpty ? _app!.appid : _app!.name}'
        '${_app!.fapAuthor.isEmpty ? '' : ' by ${_app!.fapAuthor}'}',
      );
      // Guarded rather than bare: this sits inside the try below, and a
      // rejection from it arrives after this body has returned - so the catch
      // that sets `_error` never sees it and the zone gets an unlabelled
      // [uncaught] instead. #23
      unawaited(guarded('[Flibler] remember source', _rememberSource));
      return true;
    } catch (e) {
      _error = '$e';
      _assembler.logger.error('$e');
      return false;
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  /// Reads the project's app and its icon from the manifest: the first app to
  /// run, or the manifest's first entry when it has none.
  void _readApp(Directory appDir) {
    final apps = FlipperApplication.loadManifest(appDir);
    final app = apps.firstWhere(
      (candidate) => candidate.isRunnable,
      orElse: () => apps.first,
    );
    _app = app;
    _icon = _loadIcon(app);
  }

  FlipperImage? _loadIcon(FlipperApplication app) {
    final name = app.fapIcon;
    if (name == null || name.isEmpty) return null;
    try {
      final file = File(UfbtPaths.join(app.appDir.path, name));
      if (!file.existsSync()) return null;
      return const IconCodec().fileToImage(file);
    } catch (e) {
      _assembler.logger.warning('Could not read the app icon: $e');
      return null;
    }
  }

  /// Builds the loaded project and puts it on the device right away.
  Future<bool> build() async {
    final appDir = _appDir;
    if (!canBuild || appDir == null) return false;
    _error = null;
    _buildFailure = null;
    _built = const [];
    _builtInfo = null;
    _installedPath = null;
    notifyListeners();

    try {
      // Again, for a manifest that was edited since: it is what gets built.
      // One that is gone or was moved is left to the build, which says so.
      if (AssemblerBuildService.findAppDir(appDir) case final found?) {
        _readApp(found);
      }
      _built = await _buildProject(root: appDir);
      _builtInfo = _parseBuilt();
      notifyListeners();
    } catch (e, stack) {
      final failure = FliblerBuildFailure.of(e);
      _buildFailure = failure;
      // Kept once. A project has no source bundle the server could fetch,
      // so this build ends here; a toolchain fault still moves catalog builds
      // to the server, and markLocalFault keeps it. A file error is not one:
      // it can be a file the project names. A failure dartufbt returned as a
      // result, it kept before returning. Anything else is kept here.
      if (isToolchainFailure(e)) {
        _assembler.markLocalFault(e, stack);
      } else if (!isLoggedBuildFailure(e)) {
        _assembler.logger.error('$e');
      }
      notifyListeners();
      return false;
    }
    return sendToDevice();
  }

  Future<Directory> _resolveSource() async {
    if (_kind == FliblerSourceKind.folder) {
      final dir = Directory(_folderPath);
      if (!dir.existsSync()) {
        throw GitSourceException(l10n.fliblerErrorNoFolder(_folderPath));
      }
      return dir;
    }

    final target = GitSource.parse(_repoUrl);
    _assembler.logger.info(
      'Fetching ${target.remote}'
      '${target.ref == null ? '' : ' @ ${target.ref}'}'
      '${target.subdir.isEmpty ? '' : ' (${target.subdir})'}',
    );
    return GitSource.checkout(
      target: target,
      parent: Directory(
        UfbtPaths.join(_assembler.installer.paths.stateDir.path, 'projects'),
      ),
      logger: _assembler.logger,
    );
  }

  FapInfo? _parseBuilt() {
    final file = result?.fap;
    if (file == null) return null;
    try {
      return FapInfo.parse(file.readAsBytesSync());
    } catch (e) {
      _assembler.logger.warning('Could not parse the built fap: $e');
      return null;
    }
  }

  /// Starting the app is what the user is waiting on, and it runs on whatever
  /// Flipper is in front of them - no binding, and no queue to sit behind.
  Future<void> launchOnDevice() async {
    final path = targetPath;
    if (path.isEmpty) throw StateError(l10n.fliblerErrorNothingBuilt);
    if (!deviceReady) throw StateError(l10n.fliblerErrorConnectDevice);
    await _client.appStart(
      StartRequest(name: path, args: ''),
      timeout: const Duration(seconds: 15),
    );
  }

  /// Uploads the built artifacts, as one task.
  ///
  /// The directories it makes and every file it writes go to the Flipper it
  /// started against, so switching devices mid-upload cannot leave half a
  /// build on one and half on the other.
  Future<bool> sendToDevice() => _client.activity.run(
    FlipperWork.fileTransfer,
    () => _client.runTask(FlipperRequestPriority.background, _sendToDevice),
  );

  Future<bool> _sendToDevice() async {
    final artifacts = deployable;
    if (artifacts.isEmpty || _uploading) return false;
    if (!deviceReady) {
      _error = 'Connect the device first';
      notifyListeners();
      return false;
    }

    _uploading = true;
    _uploadProgress = 0;
    _error = null;
    _installedPath = null;
    notifyListeners();

    try {
      for (final artifact in artifacts) {
        await _sendArtifact('/ext/${artifact.distPath}', artifact.fap!);
      }
      _installedPath = targetPath;
      return true;
    } catch (e) {
      _error = '$e';
      _assembler.logger.error('Failed to send: $e');
      return false;
    } finally {
      _uploading = false;
      _uploadProgress = 0;
      notifyListeners();
    }
  }

  Future<void> _sendArtifact(String path, File file) async {
    final throttle = ProgressThrottle();
    final bytes = file.readAsBytesSync();
    final task = _assembler.logger.progress(
      'Sending ${path.split('/').last}:',
      total: bytes.length,
    );
    try {
      await _mkdirs(path.substring(0, path.lastIndexOf('/')));
      _assembler.logger.build('SEND', path);
      await _client.storageWriteChunked(
        path,
        bytes,
        onProgress: (p) {
          _uploadProgress = p;
          task.update(current: (bytes.length * p).round());
          if (throttle.shouldEmit(p)) notifyListeners();
        },
      );
      task.finish();
      _assembler.logger.info('Sent ${bytes.length} bytes to $path');
    } catch (e) {
      task.fail();
      rethrow;
    }
  }

  Future<void> _mkdirs(String path) async {
    final parts = path.split('/').where((part) => part.isNotEmpty).toList();
    var current = '';
    for (final part in parts) {
      current = '$current/$part';
      try {
        await _client.storageMkdir(MkdirRequest(path: current));
      } catch (_) {}
    }
  }
}
