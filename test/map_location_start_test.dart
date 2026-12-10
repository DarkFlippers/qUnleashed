// The map asks for the user's position without waiting for the archive (#620).
//
// `initialize` used to read every file of the archive first and only then ask
// for location. The location picker needs the fix and not the pins, so on a
// large archive its centring - and the go-to-my-location button - waited for
// a scan it had no use for.
//
// The archive below never finishes listing, and the geolocator channel records
// when it is first asked. Before the change the question never came.
import 'dart:async';

import 'package:flipperlib/flipperlib.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/archive/map/controller.dart';
import 'package:qunleashed/services/archive/storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A synced Flipper that is not connected and says nothing.
class _QuietFlipper implements FlipperClient {
  @override
  bool get isConnected => false;

  @override
  String? getName() => 'Flipper';

  @override
  Stream<FlipperConnectionState> get connectionStream => const Stream.empty();

  @override
  Stream<Map<String, String>> get deviceInfoUpdates => const Stream.empty();

  /// `flipperLocationStream` is an extension over this, so it is what a fake
  /// answers - see `test/emulate_start_test.dart`.
  @override
  Stream<Main> get notificationStream => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// An archive whose listing has started and does not finish until told to.
class _SlowArchive implements ArchiveStorage {
  final Completer<List<LocalKeyEntry>> _listed = Completer();
  bool listing = false;

  @override
  Future<List<LocalKeyEntry>> listAll(
    String deviceName, {
    bool? includeSubfolders,
  }) {
    listing = true;
    return _listed.future;
  }

  void finish() => _listed.complete(const []);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('flutter.baseflow.com/geolocator');

  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('location is asked for while the archive is still being read', () async {
    final asked = Completer<void>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'checkPermission' && !asked.isCompleted) {
            asked.complete();
          }
          // Ends the request as a platform with no implementation, which is
          // the quickest way out and not what this case is about.
          throw MissingPluginException('no mock for ${call.method}');
        });

    final archive = _SlowArchive();
    final controller = MapToolController(
      client: _QuietFlipper(),
      storage: archive,
    );
    final started = controller.initialize();

    await asked.future.timeout(
      const Duration(seconds: 5),
      onTimeout: () => fail('location was not asked for'),
    );
    // Without this the case could pass on an archive that had already been
    // read, which is the order the change removed and not the one it allows.
    expect(archive.listing, isTrue);
    expect(controller.loading, isTrue);

    archive.finish();
    await started;
    controller.dispose();
  });
}
