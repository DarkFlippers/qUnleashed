import 'dart:io';

import 'package:dartufbt/dartufbt.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../settings/persist.dart';

import '../guarded.dart';
import '../http/app_http.dart';
import '../logging.dart';
import '../prefs_reader.dart';
import '../telemetry/traced.dart';
import 'backend_mode.dart';
import 'remote_build_service.dart';

export 'backend_mode.dart';

const String kOfficialIndexUrl =
    'https://update.flipperzero.one/firmware/directory.json';
const String kUnleashedIndexUrl = 'https://up.unleashedflip.com/directory.json';

enum AssemblerSdkSource {
  unleashed(kUnleashedIndexUrl),
  official(kOfficialIndexUrl),
  custom(null);

  const AssemblerSdkSource(this.url);

  final String? url;
}

final StringBuffer _terminalLine = StringBuffer();

/// Mirrors the ufbt log into the Dart console the way a terminal shows it:
/// whole lines only, and of a redrawn progress bar just its last frame.
void _mirrorToTerminal(String text) {
  final parts = text.split('\n');
  for (var i = 0; i < parts.length - 1; i++) {
    _terminalLine.write(parts[i]);
    final line = _terminalLine.toString();
    _terminalLine.clear();
    final redraw = line.lastIndexOf('\r');
    debugPrint(redraw < 0 ? line : line.substring(redraw + 1));
  }
  _terminalLine.write(parts.last);
}

enum AssemblerLineKind { message, build, raw }

class AssemblerLine {
  AssemblerLine(this.text, this.kind, [this.level]);

  String text;
  final AssemblerLineKind kind;
  final UfbtLogLevel? level;
}

enum AssemblerJob { none, sdk, toolchain, build }

class AssemblerController extends ChangeNotifier {
  AssemblerController._() {
    _logger.addSink(_onEvent);
    _logger.addSink(UfbtConsoleSink(output: _mirrorToTerminal).call);
  }

  static final AssemblerController instance = AssemblerController._();

  static const int maxLines = 3000;

  static bool get isSupported =>
      Platform.isMacOS || Platform.isLinux || Platform.isWindows;

  final UfbtLogger _logger = UfbtLogger();
  final List<AssemblerLine> lines = [];

  UfbtInstaller? _installer;
  UfbtStatus? _status;
  UfbtProgress? _progress;
  AssemblerJob _job = AssemblerJob.none;
  UfbtUpdateChannel _channel = UfbtUpdateChannel.release;
  AssemblerSdkSource _sdkSource = AssemblerSdkSource.unleashed;
  String _customIndexUrl = '';
  AssemblerBackendPreference _preference = AssemblerBackendPreference.auto;
  bool _localFaulted = false;
  bool _toolchainFaultReported = false;
  bool _pendingNewline = false;

  static const String _prefSdkSource = 'assembler_sdk_source';
  static const String _prefCustomIndexUrl = 'assembler_custom_index_url';
  static const String _prefBackend = 'assembler_backend';

  UfbtLogger get logger => _logger;
  UfbtStatus? get status => _status;
  UfbtProgress? get progress => _progress;
  AssemblerJob get job => _job;

  /// A job is running, or [installMissing] is - in the moment between its two
  /// downloads as well, so nothing else starts there.
  bool get busy => _job != AssemblerJob.none || _settingUp;
  UfbtUpdateChannel get channel => _channel;
  AssemblerSdkSource get sdkSource => _sdkSource;
  String get customIndexUrl => _customIndexUrl;
  bool get verbose => _logger.verbose;

  AssemblerBackendPreference get preference => _preference;

  /// Whether this computer can compile right now: the platform runs ufbt and
  /// its SDK and toolchain are both deployed. Read from [refreshStatus], so a
  /// state folder deleted behind the app's back shows up on the next check.
  bool get localReady => isSupported && (_status?.isReady ?? false);

  /// Where source builds run, resolved from the facts on every read: this
  /// computer while its toolchain works, the build server otherwise.
  AssemblerBackendChoice get backendChoice => resolveAssemblerBackend(
    platformSupported: isSupported,
    localReady: localReady,
    localFaulted: _localFaulted,
    preference: _preference,
  );

  AssemblerBackend get backend => backendChoice.backend;
  bool get usesServerBuild => backend == AssemblerBackend.server;

  String? get indexUrl => _sdkSource == AssemblerSdkSource.custom
      ? (_customIndexUrl.isEmpty ? null : _customIndexUrl)
      : _sdkSource.url;

  UfbtInstaller get installer => _installer ??= UfbtInstaller(
    logger: _logger,
    paths: UfbtPaths.resolve(),
    fetcher: UfbtFileFetcher(logger: _logger, url: routedUpdateServerUrl),
  );

  /// The root the ufbt fetcher sends its requests to, per the installed
  /// ServerRouter.
  ///
  /// dartufbt talks through its own `HttpClient`, so `AppHttp`'s routing
  /// never sees it: the host this session has already heard from is passed
  /// in instead. A service with no winner yet goes to its original - the
  /// firmware page fetches the same directory through `AppHttp`, and that
  /// first request is what the race runs on. Empty reads as the fetcher's
  /// own default, which is also what an uninstalled router gets.
  @visibleForTesting
  String get routedUpdateServerUrl {
    final router = AppHttp.serverRouter;
    if (router == null) return '';
    final host = Uri.parse(kOfficialIndexUrl).host;
    final winner = router.candidatesFor(host).first;
    return winner == host ? '' : 'https://$winner';
  }

  /// Where [refreshStatus] reads the deployed state from.
  ///
  /// A seam rather than a direct call, for two reasons. It is synchronous
  /// disk and process work - decoding the ufbt state files, reading the
  /// toolchain manifests, running `uname` - so a host test that does not
  /// replace it runs against whatever is in the developer's own `~/.ufbt`.
  /// And the guard in [refreshStatus] exists for exactly the states that
  /// directory can be in, which is otherwise not drivable at all.
  @visibleForTesting
  late UfbtStatus Function() readStatus = () => installer.status();

  /// The build server [builderAvailable] asks, or a test's own.
  @visibleForTesting
  RemoteBuildService remote = RemoteBuildService.instance;

  void setChannel(UfbtUpdateChannel value) {
    if (_channel == value || busy) return;
    _channel = value;
    notifyListeners();
  }

  Future<void> loadSettings() async {
    final PrefsReader reader;
    try {
      reader = PrefsReader(await SharedPreferences.getInstance());
    } catch (e, st) {
      // `_initCore` awaits this, and both entry points await that: `main`
      // ahead of `runApp`, `widgetMain` with no UI at all. So a rejection
      // here is not a setting that falls back - it is an app that never
      // appears, or a widget engine whose link keeper never comes up.
      //
      // installUncaughtHandlers would still record the error - and now that
      // ADR 0013 §1 has made Sentry the only channel, it would even be
      // reported. What it would not carry is which load failed: an uncaught
      // rejection arrives as `[uncaught]` with nothing naming the operation,
      // which is the same argument `guarded` makes. Caught here, it carries
      // its area. #124.
      LogService.warn('[Assembler] load failed: ${LogService.describe(e, st)}');
      return;
    }
    final source = reader.orNull<String>(_prefSdkSource);
    _sdkSource = AssemblerSdkSource.values.firstWhere(
      (value) => value.name == source,
      orElse: () => AssemblerSdkSource.unleashed,
    );
    _customIndexUrl = reader.or(_prefCustomIndexUrl, '');
    _preference = AssemblerBackendPreference.parse(
      reader.orNull<String>(_prefBackend),
    );
    reader.report('[Assembler]');
    refreshStatus();
    notifyListeners();
  }

  Future<void> setPreference(AssemblerBackendPreference value) async {
    if (_preference == value || busy) return;
    _preference = value;
    if (value == AssemblerBackendPreference.auto) {
      _localFaulted = false;
      refreshStatus();
    }
    notifyListeners();
    await persistSetting(
      _prefBackend,
      (prefs) => prefs.setString(_prefBackend, value.name),
    );
  }

  /// Called when this computer is what stopped a local build — a missing
  /// toolchain binary, an unreadable state folder, a process that would not
  /// start, a tool that says a part of its toolchain is broken. The server
  /// takes over until the SDK or the toolchain is deployed again.
  ///
  /// Every fault is kept here, at error level and with what ran when a tool
  /// did: the builder throws it on unlogged, and neither caller logs what it
  /// hands over. A catalog build goes on to the server, and without this line
  /// the reason it left this computer would be in the console only.
  ///
  /// A toolchain that is deployed and still fails without saying why is,
  /// besides, raised as an issue, once a run - whose own record keeps a
  /// second line for that first one. The other faults here are ones the
  /// user's machine raises and the user can usually fix, and stay logs.
  /// That one nobody can diagnose from the screen, and the one case seen was
  /// this app's: a PATH that left `cc1.exe` without its DLL, on any Windows
  /// build whose PATH held no other copy of it, which reached Sentry only as
  /// log lines nobody was alerted to. ADR 0013 §2.
  void markLocalFault(Object error, StackTrace stack) {
    final described = error is FapBuildException ? error.reported : '$error';
    _logger.error('Local builds are unavailable: $described');
    if (error is FapToolchainException && !_toolchainFaultReported) {
      _toolchainFaultReported = true;
      recordFailure('[Assembler] the local toolchain', error, stack);
    }
    if (_localFaulted) return;
    _localFaulted = true;
    notifyListeners();
  }

  bool get localFaulted => _localFaulted;

  Future<void> setSdkSource(AssemblerSdkSource value) async {
    if (_sdkSource == value || busy) return;
    _sdkSource = value;
    notifyListeners();
    await persistSetting(
      _prefSdkSource,
      (prefs) => prefs.setString(_prefSdkSource, value.name),
    );
  }

  Future<void> setCustomIndexUrl(String value) async {
    final url = value.trim();
    if (_customIndexUrl == url) return;
    _customIndexUrl = url;
    notifyListeners();
    await persistSetting(
      _prefCustomIndexUrl,
      (prefs) => prefs.setString(_prefCustomIndexUrl, url),
    );
  }

  static const Duration _probeTtl = Duration(minutes: 5);
  static const Duration _probeTimeout = Duration(seconds: 10);

  bool? _serverReachable;
  final Stopwatch _sinceProbe = Stopwatch();
  Future<bool>? _probe;

  /// Whether source builds can run at all: locally when this computer is ready
  /// to compile, otherwise a live answer from the build server that would take
  /// over. The catalog asks on every mode resolution, so the server answer is
  /// cached for [_probeTtl].
  Future<bool> builderAvailable({bool force = false}) {
    refreshStatus();
    if (backend == AssemblerBackend.local) return Future.value(true);
    if (!remote.canBuild) return Future.value(false);
    final cached = _serverReachable;
    if (!force && cached != null && _sinceProbe.elapsed < _probeTtl) {
      return Future.value(cached);
    }
    return _probe ??= _probeServer();
  }

  Future<bool> _probeServer() async {
    var reachable = false;
    try {
      await remote.serverStatus().timeout(_probeTimeout);
      reachable = true;
    } catch (e, st) {
      // The catalog offers no builds from source until its mode is resolved
      // again, which is not before this answer has expired, and does not say
      // why. This line does. `caught`: being offline is most of it, and nothing
      // to alert on. #357
      LogService.caught(
        '[Assembler] build server unreachable: ${LogService.describe(e, st)}',
      );
    }
    _serverReachable = reachable;
    _sinceProbe
      ..reset()
      ..start();
    _probe = null;
    return reachable;
  }

  void setVerbose(bool value) {
    _logger.verbose = value;
    notifyListeners();
  }

  void clearLog() {
    lines.clear();
    _pendingNewline = false;
    notifyListeners();
  }

  String logAsText() => lines.map((line) => line.text).join('\n');

  void refreshStatus() {
    if (!isSupported) return;
    try {
      _status = readStatus();
    } catch (e, st) {
      // Synchronous disk and process work: it decodes the ufbt state files,
      // reads the toolchain manifests, and shells out to `uname`. A state
      // file half-written by a power cut, an unreadable ~/.ufbt, or a PATH
      // without `uname` all throw here.
      //
      // Nine callers and none of them caught, including loadSettings - which
      // _initCore awaits before there is a UI, so this was a blank launch
      // from a file the app itself wrote. #124.
      //
      // _status keeps whatever it had, null on a first call, which reads as
      // nothing deployed. Wrong, but the settings page probes again.
      LogService.warn(
        '[Assembler] status failed: ${LogService.describe(e, st)}',
      );
    }
    // However they got there - the settings page, or ufbt outside the app -
    // a failure to install says nothing about parts now in place.
    if (localReady) _setupFailed = false;
    notifyListeners();
  }

  SdkDeployTask taskForChannel({bool force = false}) => SdkDeployTask.channel(
    channel: _channel,
    indexUrl: indexUrl,
    force: force,
  );

  Future<bool> downloadSdk({bool force = false}) =>
      _run(AssemblerJob.sdk, () => _deploySdk(force: force));

  Future<bool> _deploySdk({bool force = false}) =>
      installer.installSdk(taskForChannel(force: force));

  Future<bool> downloadToolchain({bool force = false}) =>
      _run(AssemblerJob.toolchain, () => _deployToolchain(force: force));

  Future<bool> _deployToolchain({bool force = false}) async {
    final before = installer.toolchainDeployer.status();
    _logger.info(
      'Checking toolchain: '
      '${before.isDeployed ? 'installed v${before.installedVersion}' : 'not installed'}, '
      'SDK needs v${before.version}',
    );
    final ok = await installer.installToolchain(force: force);
    final after = installer.toolchainDeployer.status();
    if (!ok) {
      _logger.error('Toolchain deploy failed');
    } else if (before.isUpToDate && !force) {
      _logger.info('Toolchain v${after.installedVersion} is up to date');
    } else {
      _logger.info('Toolchain deployed: v${after.installedVersion}');
    }
    return ok;
  }

  bool _settingUp = false;
  bool _setupFailed = false;

  /// Whether [installMissing] is under way, for the card that shows it as one
  /// run rather than two downloads. [busy] covers it as well.
  bool get settingUp => _settingUp;

  /// Whether the last [installMissing] that ran ended without both parts in
  /// place. Each way it fails writes the reason to the console. Cleared by
  /// the next attempt, and by any read that finds both parts in place,
  /// however they got there.
  bool get setupFailed => _setupFailed;

  /// What [installMissing]'s two steps deploy, or a test's stand-ins, since
  /// the real ones download hundreds of megabytes. Either runs as the
  /// settings page's downloads do ([_runJob]): holding the job, and reading
  /// the status again once it is done.
  @visibleForTesting
  late Future<bool> Function() installSdkStep = _deploySdk;
  @visibleForTesting
  late Future<bool> Function() installToolchainStep = _deployToolchain;

  /// Installs whatever [status] says this computer still needs to build: the
  /// SDK if none is deployed, then the toolchain if it is missing or is not
  /// the version the SDK asks for - in that order, as the toolchain's version
  /// is read from the SDK, and one without the other builds nothing. Stops at
  /// the first that fails. Whether both are in place at the end; false
  /// without trying while the assembler is [busy], this included, or where
  /// it cannot build at all.
  ///
  /// Each download is the settings page's own, with the channel and the
  /// index chosen there.
  Future<bool> installMissing() async {
    if (busy || !isSupported) return false;
    _settingUp = true;
    _setupFailed = false;
    notifyListeners();
    var ready = false;
    try {
      refreshStatus();
      // Each step reads the status again once it is done, so the toolchain
      // is judged against the version the new SDK names.
      if (!(_status?.sdkDeployed ?? false) &&
          !await _runJob(AssemblerJob.sdk, installSdkStep)) {
        return false;
      }
      if (!(_status?.toolchain.isUpToDate ?? false) &&
          !await _runJob(AssemblerJob.toolchain, installToolchainStep)) {
        return false;
      }
      ready = localReady;
      if (!ready) {
        // Every step that ran said it worked and the status disagrees, or
        // could not be read - which refreshStatus logs, but not to the
        // console.
        final status = _status;
        _logger.error(
          'Installed, but still not ready to build: SDK '
          '${(status?.sdkDeployed ?? false) ? 'deployed' : 'not deployed'}, '
          'toolchain ${status?.toolchain.installedVersion ?? 'none'} '
          'of ${status?.toolchain.version ?? '?'}',
        );
      }
      return ready;
    } finally {
      _settingUp = false;
      _setupFailed = !ready;
      notifyListeners();
    }
  }

  String? _buildAlias;

  String? get buildAlias => _buildAlias;

  /// Timed as one operation — ADR 0013 §3 asks for the ufbt job to become a
  /// span, and this is the one place a build runs.
  ///
  /// [alias] is deliberately **not** attached. It is the user's own name for
  /// their project, and no pattern in `Scrub` recognises one - so there is
  /// nothing between it and a report. The operation name is enough to answer
  /// "are builds slow".
  ///
  /// `traced` goes inside the busy check, so a rejected call is not recorded
  /// as a build that took no time.
  Future<T> runBuild<T>(String alias, Future<T> Function() action) async {
    if (busy) {
      // `none` would be the gap between the setup's two downloads, or the
      // wait after the last one.
      throw StateError(
        'Assembler is busy: ${_settingUp ? 'setup' : _job.name}',
      );
    }
    return traced('assembler.build', (trace) async {
      _job = AssemblerJob.build;
      _buildAlias = alias;
      _progress = null;
      notifyListeners();
      try {
        return await action();
      } finally {
        _job = AssemblerJob.none;
        _buildAlias = null;
        _progress = null;
        notifyListeners();
      }
    });
  }

  /// [_runJob], unless another job or the setup holds the assembler.
  Future<bool> _run(AssemblerJob job, Future<bool> Function() action) async {
    if (busy || !isSupported) return false;
    return _runJob(job, action);
  }

  /// Timed per job, so install, update and the rest are told apart rather
  /// than lumped under one name.
  ///
  /// `trace.failed()` because this catches its own failure and answers
  /// `false`: without it a failed SDK install would arrive as a successful
  /// operation. The same reason `FirmwareInstaller.install` needs it.
  ///
  /// Without [_run]'s check, for [installMissing], which holds the assembler
  /// across its steps and so reads as [busy] to [_run].
  Future<bool> _runJob(AssemblerJob job, Future<bool> Function() action) {
    return traced('assembler.${job.name}', (trace) async {
      _job = job;
      _progress = null;
      notifyListeners();
      var ok = false;
      try {
        ok = await action();
        if (!ok) trace.failed();
      } catch (e) {
        trace.failed('$e');
        _logger.error('Failed to run operation: $e');
      } finally {
        _job = AssemblerJob.none;
        _progress = null;
        // A fresh SDK or toolchain is the answer to whatever broke the local
        // builds, so they get another chance right away.
        if (ok) _localFaulted = false;
        // Through refreshStatus for its catch: this runs in a finally, so an
        // unreadable ufbt state here would replace whatever the operation was
        // reporting with a filesystem error from the cleanup. Unpinned: the
        // setup card's tests run their steps through here, but with a status
        // that always reads, so a change back to a bare readStatus() passes.
        refreshStatus();
      }
      return ok;
    });
  }

  void _onEvent(UfbtLogEvent event) {
    switch (event) {
      case UfbtMessageEvent():
        _append(
          AssemblerLine(
            event.formatted,
            AssemblerLineKind.message,
            event.level,
          ),
        );
        // ADR 0013 §3: `error` and `critical` reached only the Assembler
        // console, which is a screen in one feature and nothing a bug report
        // can carry. They are reported now, like every other failure the
        // app records - and from there to Sentry while reporting is on.
        //
        // `warning` and below stay where they are. The console is a build log
        // and most of its traffic is ordinary toolchain chatter; admitting it
        // would churn the 500-entry buffer the failure's own context lives in.
        if (event.level.severity >= UfbtLogLevel.error.severity) {
          LogService.error('[Assembler] ${event.formatted}');
        }
      case UfbtBuildEvent():
        for (final line in event.formatted.split('\n')) {
          _append(AssemblerLine(line, AssemblerLineKind.build));
        }
      case UfbtRawEvent():
        _appendRaw(event.text, event.newline);
      case UfbtProgressEvent(:final progress):
        // A failed task's message is not shown from here: dartufbt also logs
        // it as an error, or throws it and [_runJob] logs that.
        _progress = progress.isDone ? null : progress;
    }
    notifyListeners();
  }

  void _append(AssemblerLine line) {
    _pendingNewline = false;
    lines.add(line);
    if (lines.length > maxLines) lines.removeRange(0, lines.length - maxLines);
  }

  void _appendRaw(String text, bool newline) {
    if (_pendingNewline && lines.isNotEmpty) {
      lines.last.text += text;
    } else {
      lines.add(AssemblerLine(text, AssemblerLineKind.raw));
      if (lines.length > maxLines) {
        lines.removeRange(0, lines.length - maxLines);
      }
    }
    _pendingNewline = !newline;
  }
}
