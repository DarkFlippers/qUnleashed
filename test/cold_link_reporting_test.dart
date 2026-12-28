import 'package:flipperlib/flipperlib.dart' hide DateTime;
import 'package:flutter_test/flutter_test.dart';
import 'package:protobuf/protobuf.dart' show GeneratedMessage;
import 'package:qunleashed/services/connection/known_devices.dart';
import 'package:qunleashed/services/connection/link_service.dart';
import 'package:qunleashed/services/home_widget/cold_link.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'kept_lines.dart';

/// The only way a home-screen widget reaches a Flipper, and what it says when
/// it cannot.
///
/// This runs in the headless isolate, where there is no UI to put a failure
/// in: the widget draws its "no device" face, which is the same face it draws
/// when no device is remembered at all. The false it returns does not say
/// which of the two happened, and at info the log did not either. #103,
/// ADR 0008.
class _ColdFlipper implements FlipperClient {
  _ColdFlipper({this.dialThrows});

  /// Raised instead of connecting, when set. A bond that is gone, a radio
  /// that is off, a Flipper that is not there.
  final Object? dialThrows;

  bool connected = false;

  @override
  bool get isConnected => connected;

  @override
  bool get isConnecting => false;

  @override
  Future<FlipperDevice> connectBleAddress(
    String address, {
    String? name,
    Duration? timeout,
  }) async {
    if (dialThrows != null) throw dialThrows!;
    connected = true;
    return FlipperDevice(
      id: address,
      name: name ?? address,
      link: FlipperLink.ble,
      source: _Discovered(address),
    );
  }

  /// `ping` is an extension over this, so it resolves statically and arrives
  /// here rather than being overridable itself.
  @override
  Future<FlipperRpcBatch<T>> callRpc<T extends GeneratedMessage>(
    Main request,
    T? Function(Main frame) pick, {
    Duration timeout = const Duration(seconds: 8),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
    void Function(Main frame)? onFrame,
  }) async => FlipperRpcBatch<T>(
    commandId: 0,
    request: request,
    frames: const [],
    items: const [],
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Discovered implements BleDiscoveredDevice {
  const _Discovered(this.id);

  @override
  final String id;

  @override
  String get name => id;

  @override
  DeviceTransport get transport => DeviceTransport.ble;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

FlipperDevice _ble(String id) => FlipperDevice(
  id: id,
  name: id,
  link: FlipperLink.ble,
  source: _Discovered(id),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(recordKeptLines);

  /// Remembers one BLE device, which is what a cold start dials.
  Future<void> remember(String id) =>
      KnownDevicesStore.instance.remember(_ble(id));

  setUp(() {
    // An empty disk. `flutter_test_config.dart` rewinds the store itself, but
    // a case that remembered writes `known_devices_v1` through `_persist`, and
    // the mock store outlives the case.
    SharedPreferences.setMockInitialValues(const {});
  });

  group('a widget that could not reach its Flipper', () {
    test('says so, where the false it returns does not', () async {
      await remember('B1');
      clearKeptLines();

      final up = await ColdLink.instance.ensureConnected(
        _ColdFlipper(dialThrows: StateError('bond gone')),
        links: LinkService.instance,
      );

      expect(up, isFalse);
      expect(keptAbout('connect failed'), hasLength(1));
    });

    test('says what the radio said', () async {
      await remember('B1');
      clearKeptLines();

      await ColdLink.instance.ensureConnected(
        _ColdFlipper(dialThrows: StateError('bond gone')),
        links: LinkService.instance,
      );

      expect(keptAbout('bond gone'), hasLength(1));
    });
  });

  group('nothing to say', () {
    test('when the Flipper answers', () async {
      await remember('B1');
      clearKeptLines();

      expect(
        await ColdLink.instance.ensureConnected(
          _ColdFlipper(),
          links: LinkService.instance,
        ),
        isTrue,
      );
      expect(keptAbout('[ColdLink]'), isEmpty);
    });

    // The other half of the "no device" face, and not a failure: there is
    // nothing to dial, so nothing was tried.
    test('when no device is remembered', () async {
      final up = await ColdLink.instance.ensureConnected(
        _ColdFlipper(dialThrows: StateError('bond gone')),
        links: LinkService.instance,
      );

      expect(up, isFalse);
      expect(keptAbout('connect failed'), isEmpty);
    });

    test('when the link is already up', () async {
      await remember('B1');
      clearKeptLines();

      final client = _ColdFlipper(dialThrows: StateError('bond gone'))
        ..connected = true;

      expect(
        await ColdLink.instance.ensureConnected(
          client,
          links: LinkService.instance,
        ),
        isTrue,
      );
      expect(keptAbout('[ColdLink]'), isEmpty);
    });
  });
}
