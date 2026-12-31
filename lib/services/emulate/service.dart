import 'dart:async';
import 'dart:convert';

import 'package:flipperlib/flipperlib.dart';

import '../../components/archive/ir_buttons.dart';
import '../../components/archive/models/key.dart';
import '../../components/archive/parser.dart';
import '../exists_on_flipper.dart';
import '../guarded.dart';
import '../logging.dart';

enum EmulateError {
  notConnected,
  notEmulatable,
  appStartFailed,

  /// The app a file is handed to is not on the SD card: a .fap the firmware
  /// ships in its resources, which a Flipper can be without.
  appMissing,
  loadFileFailed,
  busy,
}

class EmulateResult {
  EmulateResult.ok() : error = null;
  EmulateResult.fail(EmulateError this.error);
  final EmulateError? error;
  bool get isOk => error == null;
}

class EmulateService {
  /// [client] is the Flipper the emulation opens on.
  ///
  /// Required: both builders have one - the emulate page takes it from the
  /// scope its pusher was in, the home-screen widget from the composition
  /// root - and a default would only hide which device a run belongs to,
  /// which is the one thing this class is careful about. ADR 0002.
  EmulateService({required this._client});

  final FlipperClient _client;
  bool _running = false;
  ArchiveKey? _activeKey;
  Future<void>? _stopFuture;

  /// The Flipper the emulation is open on, held from start to stop.
  ///
  /// An emulation belongs to the window the user tapped, so it lives only while
  /// that Flipper is the one in front of them; [_onConnection] closes it the
  /// moment another takes its place. Held rather than looked up per call
  /// precisely so that closing it lands where the scene is: by then the switch
  /// has happened, and a second appExit on a Flipper with no scene open is a
  /// firmware check failure.
  FlipperSessionBinding? _binding;

  StreamSubscription<FlipperConnectionState>? _connection;

  /// While a run is open: its app closing on the Flipper's side.
  StreamSubscription<AppStateResponse>? _closedThere;

  Future<void> _btnChain = Future<void>.value();
  bool _txHeld = false;
  bool _sceneLoaded = false;

  bool get isRunning => _running;
  ArchiveKey? get activeKey => _activeKey;

  /// Whether the Flipper answered the appExit of a stop since the last start.
  ///
  /// [stop] returns either way, after a timeout if it must, so a caller about
  /// to read what the emulation saved needs this. It vouches for those files
  /// only on Unleashed firmware that writes the MFC emulation log, which
  /// answers the exit once the app has saved; earlier firmware answers first
  /// and saves after.
  bool get exitConfirmed => _exitConfirmed;
  bool _exitConfirmed = false;

  /// Emulates [key]. [beforeLoad] runs once the app is open and before the
  /// file loads, for requests the app takes only then; a throw from it fails
  /// the start. [onClosed] is called if the app closes on the Flipper before
  /// [stop] closes it, as on Back there: the run is over by then.
  Future<EmulateResult> start(
    ArchiveKey key, {
    Future<void> Function()? beforeLoad,
    void Function()? onClosed,
  }) => _bound(() => _start(key, beforeLoad), onClosed: onClosed);

  /// Opens [appName]'s RPC scene with no file loaded, for requests of the
  /// app's own over DataExchange. [stop] closes it.
  Future<EmulateResult> open(String appName) => _bound(() async {
    final error = await _openApp(appName);
    if (error != null) return EmulateResult.fail(error);
    _running = true;
    return EmulateResult.ok();
  });

  Future<EmulateResult> _bound(
    Future<EmulateResult> Function() body, {
    void Function()? onClosed,
  }) async {
    if (!_client.isConnected) {
      return EmulateResult.fail(EmulateError.notConnected);
    }
    // Ahead of the binding, deliberately: a run still open belongs to the
    // Flipper it was started on, and closing it is that binding's job, not the
    // new one's.
    if (_running || _stopFuture != null) await stop();

    final binding = _client.bindCurrentSession();
    _binding = binding;
    _connection ??= _client.connectionStream.listen(_onConnection);
    _exitConfirmed = false;
    final result = await binding.run(body);
    if (_running) {
      _closedThere = _client
          .appStateStream()
          .where((s) => s.state == AppState.APP_CLOSED)
          .listen((_) => _closedOnFlipper(onClosed));
    } else if (_stopFuture == null) {
      // Failed with nothing open: no stop is coming to let these go.
      _release();
    }
    return result;
  }

  /// The app closed on the Flipper's side with the run open: the run is over,
  /// and a stop has nothing to close.
  void _closedOnFlipper(void Function()? onClosed) {
    // The close a stop asked for: it is not running by then.
    if (!_running) return;
    LogService.info('[Emulate] the app closed on the Flipper');
    _markStopped();
    _activeKey = null;
    _release();
    onClosed?.call();
  }

  Future<EmulateResult> _start(
    ArchiveKey key,
    Future<void> Function()? beforeLoad,
  ) async {
    // A file handed to an app of its own is opened by [launchApp], never
    // emulated: that app has no RPC scene to load it into. The callers keep
    // such files away from here already; this is the rule, not the filter.
    if (key.hasExtensionApp) {
      return EmulateResult.fail(EmulateError.notEmulatable);
    }
    final appName = key.category.flipperAppName;
    if (appName == null) return EmulateResult.fail(EmulateError.notEmulatable);

    final opened = await _openApp(appName);
    if (opened != null) return EmulateResult.fail(opened);

    try {
      await beforeLoad?.call();
    } catch (e, st) {
      LogService.warn(
        '[Emulate] request before the file failed: '
        '${LogService.describe(e, st)}',
      );
      return _closeFailed(EmulateError.appStartFailed);
    }

    try {
      await _client.appLoadFile(
        AppLoadFileRequest(path: key.remotePath),
        timeout: const Duration(seconds: 10),
      );
    } catch (e) {
      // As in [_openApp]: loadFileFailed renders one message for every way a
      // file can fail to load.
      LogService.warn('[Emulate] appLoadFile failed: $e');
      return _closeFailed(EmulateError.loadFileFailed);
    }

    _running = true;
    _activeKey = key;
    _sceneLoaded = true;
    return EmulateResult.ok();
  }

  /// Closes the app a start opened, failing the start with [error].
  Future<EmulateResult> _closeFailed(EmulateError error) async {
    // [stop] skips when nothing runs.
    _running = true;
    await stop();
    return EmulateResult.fail(error);
  }

  /// Starts [appName] in RPC mode and waits until it says so: null once it
  /// has, otherwise why not.
  Future<EmulateError?> _openApp(String appName) async {
    final started = _client
        .appStateStream()
        .firstWhere((s) => s.state == AppState.APP_STARTED)
        .then<bool>((_) => true)
        .timeout(const Duration(seconds: 10), onTimeout: () => false)
        .catchError((_) => false);

    try {
      await _client.appStart(
        StartRequest(name: appName, args: 'RPC'),
        timeout: const Duration(seconds: 10),
      );
    } on FlipperRpcAppSystemLockedException {
      return EmulateError.busy;
    } on FlipperRpcBusyException {
      return EmulateError.busy;
    } catch (e) {
      // The error returned is the surface, and it carries a category rather
      // than a cause: the page renders "could not open the app" for it, the
      // same words for a firmware that refused and a link that went. This is
      // the only place the difference exists.
      LogService.warn('[Emulate] appStart failed: $e');
      return EmulateError.appStartFailed;
    }

    final ready = await started;
    if (!ready) {
      LogService.info(
        '[Emulate] APP_STARTED not seen, proceeding after fallback',
      );
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
    return null;
  }

  Future<EmulateResult> launchApp(ArchiveKey key) async {
    if (!_client.isConnected) {
      return EmulateResult.fail(EmulateError.notConnected);
    }

    final appName = key.appName;
    if (appName == null) return EmulateResult.fail(EmulateError.notEmulatable);

    final failure = await _appStartFailure(appName, key);
    if (failure == null) return EmulateResult.ok();
    // Over RPC an app the loader does not know comes back as invalid
    // parameters: rpc_app.c maps the loader's unknown-app status to it and
    // drops the loader's message. Only that answer is looked into, and only
    // for a path, since a name has no file to look for. Any other answer
    // means the loader found the app, or was locked before it looked, which
    // another request would only meet again; and no answer means another
    // request would only wait on the same link.
    if (failure is! FlipperRpcInvalidParametersException || !_isPath(appName)) {
      return _launchFailed(key, failure);
    }

    // A firmware that built the app in knows it by a name, and has no .fap at
    // the path. Any failure but "unknown" is then the answer: the loader
    // found the app by that name and could not start it, or was locked, or
    // did not answer - none of which a stat would change.
    final legacyName = key.legacyAppName;
    Object? legacyFailure;
    if (legacyName != null) {
      legacyFailure = await _appStartFailure(legacyName, key);
      if (legacyFailure == null) return EmulateResult.ok();
      if (legacyFailure is! FlipperRpcInvalidParametersException) {
        return _launchFailed(key, legacyFailure, by: legacyName);
      }
    }

    // The stat is trusted over the refusal's mapping. The firmware's 125 kHz
    // RFID app looks for the T5577 app the same way before handing it a dump.
    String found;
    try {
      if (!await existsOnFlipper(_client, appName)) {
        LogService.caught(
          '[Emulate] the app for .${key.extension} is not on the SD card',
        );
        return EmulateResult.fail(EmulateError.appMissing);
      }
      found = 'the stat found the app';
    } catch (e) {
      found = 'the stat of the app: $e';
    }
    // The app is there, or the stat could not say: either way the start's
    // failure is the answer. What else was tried goes into its line rather
    // than lines of its own: the start by name was refused the same way, and
    // a stat that fails is usually the link going.
    return _launchFailed(
      key,
      failure,
      also: [
        if (legacyFailure != null) 'the start by $legacyName: $legacyFailure',
        found,
      ],
    );
  }

  /// What starting [name] with [key]'s file threw, or null when it started.
  Future<Object?> _appStartFailure(String name, ArchiveKey key) async {
    try {
      await _client.appStart(
        StartRequest(name: name, args: key.remotePath),
        // A .fap is read off the SD card before the loader answers; every
        // other start by path in the app gives it 15 seconds.
        timeout: Duration(seconds: _isPath(name) ? 15 : 10),
      );
      return null;
    } catch (e) {
      return e;
    }
  }

  /// The result of a start that failed with [e], logged unless the Flipper
  /// was only busy. [by] names the start that failed when it was the retry by
  /// [ArchiveKey.legacyAppName] rather than the start of
  /// [ArchiveKey.appName]; [also] is what else was tried, folded into the
  /// same line.
  EmulateResult _launchFailed(
    ArchiveKey key,
    Object e, {
    String? by,
    List<String> also = const [],
  }) {
    if (e is FlipperRpcAppSystemLockedException ||
        e is FlipperRpcBusyException) {
      return EmulateResult.fail(EmulateError.busy);
    }
    // As in [_openApp], for the start that opens an app for the user to drive.
    // The category and extension rather than the app: a path's file name
    // goes out as `<name>`, and the file name is the half that says which
    // app. [by] is a name, never a path, so it goes out as it is.
    LogService.warn(
      '[Emulate] launchApp failed for ${key.category.name} '
      '.${key.extension}${by == null ? '' : ' by $by'}: '
      '$e${[for (final a in also) ', and $a'].join()}',
    );
    return EmulateResult.fail(EmulateError.appStartFailed);
  }

  /// Whether [app] is a launch path rather than an app name.
  static bool _isPath(String app) => app.startsWith('/');

  Future<String?> fetchProtocol(ArchiveKey key) async {
    try {
      final bytes = await _client.storageReadChunked(key.remotePath);
      final content = utf8.decode(bytes, allowMalformed: true);
      return parseArchiveKeyMetaContent(key.category, content).protocol;
    } catch (e) {
      // Not a failure the caller treats as one: a null protocol resolves to
      // a different launch method, so the button quietly does something other
      // than what the file asks for.
      LogService.warn('[Emulate] could not read the protocol: $e');
      return null;
    }
  }

  /// Keys the transmitter. Tells whether it is keyed when the future ends.
  ///
  /// False is a press the Flipper never took: the five-second RPC timeout
  /// over a link that has gone is the ordinary way, and the scene failing to
  /// reload before it is the other. The caller cannot see either from the
  /// log, and the home-screen widget flashed "sent" for both. #104.
  Future<bool> sendPress() {
    return _enqueueButton(
      'button press',
      () => _onDevice(() async {
        // Already keyed, so the press the caller asked for is in effect.
        if (_txHeld) return true;
        if (!_sceneLoaded) {
          if (!await _reloadForSend()) return false;
        }
        await _client.appButtonPress(
          AppButtonPressRequest(),
          timeout: const Duration(seconds: 5),
        );
        _txHeld = true;
        return true;
      }),
    );
  }

  /// Unkeys the transmitter. Tells whether it is unkeyed when the future ends.
  Future<bool> sendRelease() {
    return _enqueueButton(
      'button release',
      () => _onDevice(() async {
        // Nothing keyed, so there is nothing to release and nothing failed.
        if (!_txHeld) return true;
        _txHeld = false;
        await _client.appButtonRelease(
          AppButtonReleaseRequest(),
          timeout: const Duration(seconds: 5),
        );
        _sceneLoaded = false;
        return true;
      }),
    );
  }

  /// Sends [button] of the remote that is open, once. Tells whether the
  /// Flipper sent it: false, among the rest, when the file no longer has the
  /// button.
  ///
  /// One request where the firmware has it, because a press and a release
  /// repeat the signal for as long as the link takes between the two, and a
  /// volume button may go up several steps.
  Future<bool> sendButton(IrButton button) => _enqueueButton(
    'infrared button',
    () => _onDevice(() async {
      // Null leaves the name to find the button: the firmware goes by a name
      // whenever it is given one.
      final index = button.index;
      // By its place the firmware sends whatever is there now.
      if (index != null && !await _isStillAt(index, button.name)) return false;
      final name = index == null ? button.name : null;

      if (await _takesPressRelease()) {
        await _client.appButtonPressRelease(
          AppButtonPressReleaseRequest(args: name, index: index),
        );
        return true;
      }
      await _client.appButtonPress(
        AppButtonPressRequest(args: name, index: index),
        timeout: const Duration(seconds: 5),
      );
      await _client.appButtonRelease(
        AppButtonReleaseRequest(),
        timeout: const Duration(seconds: 5),
      );
      return true;
    }),
  );

  Future<bool> _isStillAt(int index, String name) async {
    final bytes = await _client.storageReadChunked(
      _activeKey!.remotePath,
      priority: FlipperRequestPriority.foreground,
    );
    final buttons = parseIrButtons(bytes);
    return index < buttons.length && buttons[index].name == name;
  }

  /// Whether the firmware knows `AppButtonPressReleaseRequest`, which came
  /// with version 0.25 of the protocol, in December 2024.
  ///
  /// Asked rather than tried: older firmware cannot decode a request it does
  /// not know, and ends the session over it.
  Future<bool> _takesPressRelease() async {
    final answer = await _client.protobufVersion();
    final version = answer.items.firstOrNull;
    if (version == null) return false;
    return version.major > 0 || version.minor >= 25;
  }

  /// Runs [body] against the Flipper the emulation is open on.
  ///
  /// Falls back to the active session only when nothing is open, which is the
  /// case for the calls that do not belong to a run - fetching a protocol, or
  /// launching an app the user then drives themselves afterwards.
  Future<T> _onDevice<T>(Future<T> Function() body) {
    final binding = _binding;
    return binding == null ? body() : binding.run(body);
  }

  void _onConnection(FlipperConnectionState state) {
    // Gone from the screen means gone: an emulation is the window the user
    // tapped, and the Flipper they have moved on from should not be left
    // holding it open with nothing driving it. The link simply dropping is not
    // this - it comes back, and the scene with it.
    if (state.event == FlipperConnectionEvent.deviceChanged) {
      unawaited(guarded('[Emulate] stop on device change', stop));
    }
  }

  Future<bool> _reloadForSend() async {
    final key = _activeKey;
    if (key == null) return false;
    for (var attempt = 0; attempt < 4; attempt++) {
      try {
        await _client.appLoadFile(
          AppLoadFileRequest(path: key.remotePath),
          timeout: const Duration(seconds: 10),
        );
        _sceneLoaded = true;
        return true;
      } catch (e) {
        // Per attempt, and there are four of them in under a second - the
        // tally below is what says the run gave up.
        LogService.info(
          '[Emulate] reload before send failed (try $attempt): $e',
        );
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
    }
    // Four tries and the scene is still not on the device, so the press that
    // follows is never sent. Nothing on screen says so - the button behaves
    // as it always does, which is #104 - and the lines above do not survive a
    // release build, so without this the one failure the user can feel leaves
    // no record anywhere.
    LogService.warn('[Emulate] gave up reloading "${key.remotePath}" to send');
    return false;
  }

  /// Queues [op] behind whatever button command is already in flight.
  ///
  /// [what] names it because they all fail the same way - an RPC timeout over
  /// a link that has gone - and an entry saying only
  /// "button command" cannot be told apart from its neighbour.
  ///
  /// The predecessor is awaited inside guarded rather than chained ahead of it,
  /// so the future stored in _btnChain cannot reject and a failed command
  /// cannot strand the ones behind it.
  ///
  /// The outcome reaches the caller through a flag rather than the future,
  /// for that reason: [guarded] swallows the throw by contract, and the
  /// returned future is `next.then(...)`, which inherits never rejecting.
  /// A run that never happened - the queue drained after stop() - reports
  /// false, because nothing reached the Flipper either way.
  Future<bool> _enqueueButton(String what, Future<bool> Function() op) {
    final previous = _btnChain;
    // False until the operation says otherwise, which covers both ways it
    // can fail to reach the Flipper: a throw, which guarded swallows before
    // the assignment happens, and a run that never started because stop()
    // emptied the chain while this was queued. No onFailure hook for that
    // reason - it would only assign what is already there.
    var sent = false;
    final next = guarded('[Emulate] $what', () async {
      await previous;
      // Read after the wait, not before: stop() clears it while this is
      // queued, and a press that ran anyway would leave the transmitter
      // keyed with no release behind it.
      if (_running) sent = await op();
    });
    _btnChain = next;
    return next.then((_) => sent);
  }

  Future<void> stop() {
    // With nothing open the stop ends inside the call, clearing a future not
    // stored yet: stored after, it would answer every later stop.
    if (!_running && _stopFuture == null) return Future<void>.value();
    return _stopFuture ??= _doStop();
  }

  Future<void> _doStop() => _onDevice(_doStopOnDevice);

  Future<void> _doStopOnDevice() async {
    try {
      if (!_running) return;
      _markStopped();

      // The handler goes on at creation, not at the await below. `_safeExit`
      // sits between the two and spans event-loop turns, and a future that
      // rejects while nothing is listening is reported unhandled there and
      // then - attaching a catch afterwards is too late. The sibling in
      // `_openApp` does it this way. #23
      final closed = _client
          .appStateStream()
          .firstWhere((s) => s.state == AppState.APP_CLOSED)
          .timeout(
            const Duration(seconds: 5),
            onTimeout: () => AppStateResponse(state: AppState.APP_CLOSED),
          )
          .catchError((Object e) {
            // Stays at info: the five-second timeout above answers the case
            // this is here for - a device that simply does not say it closed -
            // by returning APP_CLOSED itself. The state stream carries no
            // errors, so what reaches here is it ending with the client.
            LogService.info('[Emulate] wait APP_CLOSED failed: $e');
            return AppStateResponse(state: AppState.APP_CLOSED);
          });

      await _safeExit();
      await closed;

      _activeKey = null;
    } finally {
      _release();
      _stopFuture = null;
    }
  }

  /// Nothing runs, so nothing is keyed or loaded.
  void _markStopped() {
    _running = false;
    // Not reset by a start: the next press would take itself for sent.
    _txHeld = false;
    _sceneLoaded = false;
  }

  /// Lets go of the session a start bound, and of the link and the app it
  /// watched.
  void _release() {
    _binding = null;
    // Read into locals before the fields are cleared. `guarded` calls its
    // task inside its `try`, so the body does start before the next line -
    // but relying on that to decide which subscription gets cancelled is a
    // worse thing to leave behind than one extra variable.
    final connection = _connection;
    final closedThere = _closedThere;
    _connection = null;
    _closedThere = null;
    unawaited(
      guarded('[Emulate] release listeners', () async {
        await connection?.cancel();
        await closedThere?.cancel();
      }),
    );
  }

  Future<void> _safeExit() async {
    try {
      await _client.appExit(
        AppExitRequest(),
        timeout: const Duration(seconds: 5),
      );
      _exitConfirmed = true;
    } catch (e) {
      _exitConfirmed = false;
      // The app is left running on the Flipper, and the next emulate the
      // user starts comes back "device busy" - a symptom one step removed
      // from its cause, with nothing connecting the two.
      LogService.warn('[Emulate] appExit failed: $e');
    }
  }
}
