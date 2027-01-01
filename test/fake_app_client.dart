import 'dart:async';
import 'dart:convert';

import 'package:flipperlib/flipperlib.dart' hide DateTime, File;
import 'package:qunleashed/components/archive/category.dart';
import 'package:qunleashed/components/archive/models/key.dart';

import 'archive_fakes.dart';
import 'quiet_device_title.dart';

/// A Flipper that answers the calls `EmulateService` makes, and refuses
/// whichever of them a test says to.
///
/// Shared rather than copied: `appStart`, `appLoadFile`, `appExit` and
/// `storageReadChunked` are all extensions on `FlipperClient`, resolved
/// statically, so every test that drives this service has to fake the same
/// one method underneath them. Two files did before this was pulled out.
class FakeAppClient with QuietDeviceTitle, FlipperRpcFake {
  /// Hardly a test here writes, so one that starts to is told. A null
  /// [writeFailure] lets it.
  FakeAppClient() {
    writeFailure = UnsupportedError('no write is answered here');
  }

  final _frames = StreamController<Main>.broadcast();
  final _connection = StreamController<FlipperConnectionState>.broadcast();

  bool connected = true;

  /// Holds `appStart` back until completed, when set: a slow start.
  Completer<void>? startGate;

  /// Holds `appExit` back until completed, when set: a slow stop.
  Completer<void>? exitGate;

  /// Raised instead of answering `appStart`, when set.
  Object? startThrows;

  /// Raised instead of answering `appStart` of the app with that name or
  /// path, ahead of [startThrows]: a firmware that knows an app by one and
  /// not the other.
  final startThrowsFor = <String, Object>{};

  /// Raised instead of answering `appLoadFile`, when set.
  Object? loadThrows;

  /// Raised instead of answering `appExit`, when set.
  Object? exitThrows;

  /// Raised instead of answering `appDataExchange`, when set.
  Object? exchangeThrows;

  /// Called as each `appStart` is answered.
  void Function()? onStart;

  /// Called with what each `appDataExchange` sent, once it is answered: where
  /// the app's own reply is pushed from.
  void Function(String data)? onExchange;

  /// Raised instead of answering a storage read, when set.
  Object? readThrows;

  /// Raised instead of answering a storage stat, when set. A refusal with
  /// `FlipperRpcStorageNotExistException` is a file that is not there.
  Object? statThrows;

  /// Raised instead of answering `appButtonPress` or
  /// `appButtonPressRelease`, when set. A five-second
  /// RPC timeout over a link that has gone quiet is the real one.
  Object? pressThrows;

  /// Raised instead of answering `appButtonRelease`, when set.
  Object? releaseThrows;

  /// The minor version of the protocol the firmware speaks.
  int protocolMinor = 25;

  /// What a storage read answers with when it does not throw.
  String fileBody = '';

  /// Whether the app ever reports itself started. False is the real case
  /// where the fallback delay has to carry the call.
  bool reportsStarted = true;

  final calls = <String>[];

  /// How long each `appStart` in [calls] was given, in seconds, in order.
  final startTimeouts = <int>[];

  Future<void> close() async {
    await _frames.close();
    await _connection.close();
  }

  /// Sends [text] as the Flipper's app does, unasked, over DataExchange.
  void push(String text) => _frames.add(
    Main(appDataExchangeRequest: DataExchangeRequest(data: utf8.encode(text))),
  );

  /// Another Flipper taking this one's place, already connected.
  void switchDevice() => _connection.add(
    const FlipperConnectionState(
      mode: FlipperMode.rpc,
      device: null,
      connected: true,
      event: FlipperConnectionEvent.deviceChanged,
    ),
  );

  /// The link going.
  void drop() {
    connected = false;
    _connection.add(
      const FlipperConnectionState(
        mode: FlipperMode.disconnected,
        device: null,
        connected: false,
      ),
    );
  }

  /// The app closing on the Flipper unasked, as on Back there.
  void closeApp() => _notify(AppState.APP_CLOSED);

  void _notify(AppState state) => scheduleMicrotask(
    () => _frames.add(Main(appStateResponse: AppStateResponse(state: state))),
  );

  @override
  bool get isConnected => connected;

  @override
  Stream<FlipperConnectionState> get connectionStream => _connection.stream;

  /// Something still listens to the link.
  bool get connectionWatched => _connection.hasListener;

  /// Something still listens to what the Flipper sends unasked.
  bool get notificationsWatched => _frames.hasListener;

  /// Where `appStateStream()` gets its frames: the API is an extension over
  /// this, so faking it is faking the notification stream.
  @override
  Stream<Main> get notificationStream => _frames.stream;

  /// Unbound, which is what the real one returns with nothing connected.
  @override
  FlipperSessionBinding bindCurrentSession() =>
      const FlipperSessionBinding.unbound();

  @override
  void noteRequest(
    Main request,
    Duration timeout,
    FlipperRequestPriority priority,
  ) {
    if (request.hasAppStartRequest()) startTimeouts.add(timeout.inSeconds);
  }

  @override
  Future<List<Main>> framesFor(Main request) async {
    if (request.hasAppStartRequest()) {
      if (startGate case final gate?) await gate.future;
      final r = request.appStartRequest;
      calls.add('appStart(${r.name}, ${r.args})');
      final thrown = startThrowsFor[r.name] ?? startThrows;
      if (thrown != null) throw thrown;
      onStart?.call();
      if (reportsStarted) _notify(AppState.APP_STARTED);
      return const [];
    }
    if (request.hasAppLoadFileRequest()) {
      calls.add('appLoadFile(${request.appLoadFileRequest.path})');
      if (loadThrows != null) throw loadThrows!;
      return const [];
    }
    if (request.hasAppDataExchangeRequest()) {
      final data = utf8.decode(request.appDataExchangeRequest.data);
      calls.add('appDataExchange($data)');
      if (exchangeThrows != null) throw exchangeThrows!;
      if (onExchange case final answer?) scheduleMicrotask(() => answer(data));
      return const [];
    }
    if (request.hasAppExitRequest()) {
      if (exitGate case final gate?) await gate.future;
      calls.add('appExit');
      if (exitThrows != null) throw exitThrows!;
      _notify(AppState.APP_CLOSED);
      return const [];
    }
    if (request.hasStorageReadRequest()) {
      calls.add('storageRead(${request.storageReadRequest.path})');
      if (readThrows != null) throw readThrows!;
      return [contentsOf(fileBody)];
    }
    if (request.hasStorageStatRequest()) {
      calls.add('storageStat(${request.storageStatRequest.path})');
      if (statThrows != null) throw statThrows!;
      return [Main(storageStatResponse: StatResponse())];
    }
    if (request.hasSystemProtobufVersionRequest()) {
      return [
        Main(
          systemProtobufVersionResponse: ProtobufVersionResponse(
            major: 0,
            minor: protocolMinor,
          ),
        ),
      ];
    }
    if (request.hasAppButtonPressRequest()) {
      if (pressThrows != null) throw pressThrows!;
      final button = request.appButtonPressRequest.args;
      calls.add('appButtonPress${button.isEmpty ? '' : '($button)'}');
      return const [];
    }
    if (request.hasAppButtonPressReleaseRequest()) {
      if (pressThrows != null) throw pressThrows!;
      final r = request.appButtonPressReleaseRequest;
      calls.add('appButtonPressRelease(${r.args}, ${r.index})');
      return const [];
    }
    if (request.hasAppButtonReleaseRequest()) {
      if (releaseThrows != null) throw releaseThrows!;
      calls.add('appButtonRelease');
      return const [];
    }
    calls.add('unexpected ${request.whichContent()}');
    return const [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ArchiveKey key() => ArchiveKey(
  name: 'garage',
  category: ArchiveCategory.subghz,
  state: ArchiveKeyState.synced,
  extension: '.sub',
  remotePath: '/ext/subghz/garage.sub',
);

/// An RPC failure of [T]'s kind. The response carries no status the service
/// reads; it is the type that decides the answer.
FlipperRpcException rpcFailure(FlipperRpcException Function(Main) build) =>
    build(Main());
