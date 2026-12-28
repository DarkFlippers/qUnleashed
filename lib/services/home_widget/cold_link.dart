import 'dart:async';

import 'package:flipperlib/flipperlib.dart';

import '../connection/connect_report.dart';
import '../connection/known_devices.dart';
import '../connection/link_service.dart';
import '../logging.dart';

/// The bare link a home-screen widget needs: the last remembered BLE device,
/// dialled straight by its address and answering a ping. Nothing is scanned
/// for and nothing else is requested — no device info, no battery, no
/// archive — so the file goes out as soon as the radio is up. When the app is
/// opened later, the device page finds the live session and fills in the rest.
class ColdLink {
  ColdLink._();

  static final ColdLink instance = ColdLink._();

  static const Duration _connectingWait = Duration(seconds: 15);

  Future<bool>? _inFlight;

  /// [links] is told that the user asked for the link, since it is not the one
  /// that dials it.
  Future<bool> ensureConnected(
    FlipperClient client, {
    required LinkService links,
  }) {
    if (client.isConnected) return Future.value(true);
    return _inFlight ??= _connect(
      client,
      links,
    ).whenComplete(() => _inFlight = null);
  }

  Future<bool> _connect(FlipperClient client, LinkService links) async {
    if (client.isConnecting) {
      return _awaitConnected(client);
    }

    final known = KnownDevicesStore.instance;
    await known.load();
    final last = known.lastDevice;
    if (last == null) {
      LogService.info('[ColdLink] no remembered device');
      return false;
    }

    links.bluetoothAskedFor(last.id);
    try {
      await client.connectBleAddress(last.id, name: last.name);
      await client.ping(PingRequest(data: const [0x51, 0x55]));
    } catch (e, st) {
      // The only way a home-screen widget reaches a Flipper, and it runs in
      // the headless isolate where there is no UI to put anything in - the
      // widget just draws its "no device" face, which is the same face it
      // draws when none is remembered. The false below says nothing about
      // which of the two happened, which is why the kind goes out separately.
      //
      // Reportable here only because `Telemetry.start` runs in `_initCore`
      // rather than `_runApp`: the sink exists on this path precisely because
      // of the invariant that nothing assembled in `_runApp` does. ADR 0013 §2.
      LogService.warn('[ColdLink] connect failed: $e');
      reportConnectFailure(e, st, attempt: ConnectAttempt.auto, isBle: true);
      return false;
    }
    return client.isConnected;
  }

  Future<bool> _awaitConnected(FlipperClient client) async {
    try {
      final state = await client.connectionStream
          .firstWhere((s) => !s.connecting)
          .timeout(_connectingWait);
      return state.connected;
    } catch (_) {
      return client.isConnected;
    }
  }
}
